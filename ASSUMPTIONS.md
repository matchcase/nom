# Assumptions

An excavation, not a plan. Each entry names something nom currently treats as
given, traces why it was adopted, and asks what structure it hides.

The method is Euclid's fifth postulate. It was assumed because the proofs
wanted it and because it looked self-evident. Dropping it did not break
geometry — it revealed that Euclidean space was one model among many, and the
others turned out to be the ones physics needed. Every assumption below was
adopted for tractability. `turn-call-limit`'s own comment says so outright:
*"the quantity it feeds has to be solvable for the segment limit, and two
unknowns are not."* A constant chosen to make an equation solvable is a
postulate chosen to make a proof go through, and it cuts models out of the
space exactly the same way.

The governing criterion throughout: **a harness should be no more specific than
necessary.** What follows is a list of places nom is more specific than
necessary, ordered from surface to root.

---

## A0. That nom is a coding agent

**Where it lives:** `tools.sls` (file, search, exec, git), the built-in tool
schemas at `provider.sls:255`, `workspace` in `client-initialize!`, the
git-state digest preconditions.

**Why adopted:** it is the work we wanted done.

**What it blocks:** nothing structural, and this is the good news of the
exercise. The core — store, reducer, context, policy, budget — never mentions a
file. The domain assumption is concentrated in two modules and is genuinely a
leaf. It is not load-bearing and is not the interesting assumption.

**Weaker structure:** the workspace is one *effect domain* among possible
others. Nothing needs to change for that to be true; it already nearly is.

The rest of this document is about assumptions that are *not* leaves.

---

## A1. That the oracle is a turn-based chat model

**Where it lives:** everywhere. `turn-call-limit` (`policy.sls:637`),
`route-turn-limit`, `output-limit`, `protocol-closed`, closure certificates,
the fold split geometry, token accounting, `usage-token-ceiling`.

**Why adopted:** the Chat Completions shape — an alternating message list, a
turn that ends, a token budget — was taken as the shape of *interaction* rather
than as one provider's wire format.

**What it blocks:** oracles that are humans. Oracles that are programs, caches,
or other nom instances. Oracles that stream without turn boundaries. Oracles
consulted concurrently and compared.

**The cost already paid:** every defect found this week — BONE-16 through
BONE-21, six of six — is in machinery that exists only because a turn is a
distinguished thing with a worst-case byte width. That subsystem is not
protecting the work. It is reconciling nom to a wire format.

**Weaker structure:** an oracle is anything that maps a request to an outcome.
Turn structure is a property of *one adapter*, not of nom.

---

## A2. That the provider is a subsystem rather than an effect

**Where it lives:** `provider.sls`, 2,397 lines, against `tools.sls` at 894.

**Why adopted:** the model felt categorically different from a tool — it is
what *decides*, and tools are what it decides to do.

**What it blocks:** this is the sharpest structural finding here. nom already
models a tool call completely: proposal → authorization → effect → receipt,
with preconditions, budget reservation, reconciliation, and a recorded outcome.
A model call is the same shape. It has a request, a cost, a latency, a
failure mode, and an outcome worth recording.

Because the provider is special instead of being an effect, it does not inherit
machinery that already exists: approval gating, caching by request digest,
budget reservation on the same path as everything else, retry under a uniform
policy, and — most of all — **substitutability**. If the oracle were an effect,
answering a model call with a human, a cache, a fixture, or a different model
would be an adapter choice rather than a subsystem.

**Weaker structure:** deciding is an effect. `provider.sls` collapses into an
adapter behind the interface `tools.sls` already implements.

---

## A3. That context is accumulated rather than computed

**Where it lives:** `context-path` (`context.sls:379`) walks a parent chain to
build the prompt. The fold subsystem exists to keep that chain short.

**Why adopted:** because the wire format is a list of messages, the natural
implementation is a list that grows, and the natural response to unbounded
growth is compaction.

**What it blocks:** everything the fold was built to solve. If the prompt is a
*projection* — a function of the frame and the store, computed per invocation —
then there is no accumulated object to compact. There is a selection function,
and it is a parameter. Summarize-and-append is one such function. Retrieval is
another. Full history is another. Recency-plus-pins is another.

nom already holds every fact in the store, and folds already retain their source
nodes (`context.sls:1298`), so nothing needs to be added for this to be
possible. The fold's real error is not any of the six bounds I fixed. It is that
it treats the prompt as an object with a history rather than a view with a
query.

**Weaker structure:** `prompt = f(frame, store)`, with `f` an argument.

---

## A4. That there is a session

**Where it lives:** `session-entity` is singular. `session-lineage`
(`reducer.sls:227`) returns *the* lineage. 34 references in the reducer. The
protocol prompt says "nom's **single session identity**."

**Why adopted:** a session bundles four things that each seemed to need an
owner — identity, budget, lifetime, and history — and bundling them made each
one easy to find.

**What it blocks:** the four are independent. A computation could outlive the
session that started it. Two computations could share a budget without sharing
a history. A history could have no owner. A computation could be resumed by
someone who did not start it, or by no one, on a schedule.

More immediately: one session with one identity means **one voice**. No debate,
no ensemble, no second opinion, no adversarial check, no human and model
disagreeing inside the same computation.

**Weaker structure:** identity, budget, lifetime and lineage as separate
entities, related by reference rather than by containment.

---

## A5. That history is linear

**Where it lives:** `state-context-head state lineage` — one head per lineage,
one lineage per session. `context-path` walks a chain.

**Why adopted:** a chat transcript is a list, and the loop that produces it
appends.

**What it blocks:** the entire reason to have first-class continuations. A
continuation does not have *a* successor; the point of making it a value is
that it may have many. Branch, speculate, compare, merge, abandon — all of them
require the head to be plural, and all of them are currently inexpressible.

nom stores continuations and never invokes one twice. The event log's
determinism is bought and never spent.

**Weaker structure:** a DAG of frames with many live heads, and a scheduler
choosing among them.

---

## A6. That re-invocation is safe — unexamined, and it is not

This one is a discovery of the exercise rather than a restatement, and it is the
most important entry here.

A5 says frames should be re-invocable. But effects are **irreversible**. Writing
a file, running a command, pushing a commit — re-invoking a frame that contains
one does not re-decide it, it re-does it. First-class control and irreversible
effects are in direct tension, and nom has never had to confront it because it
never re-invokes anything.

Taking continuations seriously therefore *forces* a question nom has not asked:
what makes a branch isolated? Three answers exist — effects that are pure and
replayable, effects that are compensable, or branches that get their own world.

And nom already has the third. **It is a git repository.** A branch of the
computation is a branch of the workspace. The compensation mechanism has been
sitting in the effect domain the whole time, used only for its digest as a
precondition.

This is the shape the whole re-imagining predicted: usefulness arriving from the
principle in a form nobody would have put on a feature list. "Implement
first-class control faithfully" and "use git as the isolation boundary for
speculative execution" do not look related until you trace the assumption.

**Weaker structure:** an effect declares its compensation, or its domain
declares its isolation. Both are adapter concerns.

---

## A7. That work terminates with an answer

**Where it lives:** `nom_answer`, "Finish this work turn with a user-facing
answer." Terminal states throughout the reducer.

**Why adopted:** a request-response product shape.

**What it blocks:** standing computations. Monitors. Watchers. Anything whose
value is its ongoing behavior rather than its return value. Also anything whose
result is consumed by another computation rather than by a person — the word
*user-facing* is doing real narrowing here.

**Weaker structure:** a frame yields a value to *its caller*. Whether the caller
is a person is not nom's business.

---

## A8. That the user is outside the system

**Where it lives:** `nom_question` is a distinguished blocking action.
`client-respond!`, `client-grant!`, `client-deny!` are all special entry points.

**Why adopted:** the user is who nom is for, so the user is the boundary.

**What it blocks:** if a human is an oracle (A2), asking a question is invoking
one, and approval is an oracle that answers yes or no. The special-casing exists
only because the oracle interface is not general. Every human-in-the-loop
pattern collapses into a scheduling choice.

**Weaker structure:** the user is an oracle with high latency and high value.

---

## A9. That the interface is a chat

**Where it lives:** `client-chat`, `client-send!`, `client-steer!`,
`client-react!`, `client-remove-reaction!` with emoji, `client-retry-fold!`.

**Why adopted:** it is what the TUI was going to render.

**What it blocks:** `client-retry-fold!` is the tell. An internal compaction
mechanism is exposed as a user gesture, which means the product surface has
been shaped by an implementation detail that A3 says should not exist. Emoji
reactions are in the mutation surface of a computation substrate.

**Weaker structure:** chat is one client over a general interface, and it should
be able to name nothing that A0–A8 do not justify.

---

## A10. That certifying conformance is certifying the task

**Where it lives:** all twenty suites. `reducer`/`store`/`scaling` certify that
replay is byte-deterministic. `provider cache`/`context` certify that the stable
prefix is byte-identical across turns. `capacity` certifies that a bounded
projection stays under the window. `provider conformance` certifies that the
adapter matches its declared wire contract. `policy`/`tools` certify that a
proposal validates before execution. `architecture` certifies that scenarios
reach the states the design says they reach.

**Why adopted:** it was never adopted. It was never noticed. Conformance is what
a soundness contract asks for, nom is unusually good at it, and every claim in
`CONTRACT.md` is a conformance claim, so the absence of any other kind of claim
never presented itself as a choice.

**What it blocks:** Bennett's Definition 3 says
`M_α = {l ∈ L_v : Z_{S_α} ∩ Z_l = D_α}`. Membership requires `D_α` — the set of
*correct* decisions. Not one nom check asks whether a decision **completed a
task**. So nom has never computed `D_α`, has never computed `M_α`, and every
claim it has made about weakness has been a claim about an unpopulated
constraint set. The razor has been running open-loop, with `AGENT.md` doing the
job of `S_α` informally, in prose, without a decision procedure.

Three things previously filed as separate problems have this one cause:

- **`TODO.md` §2 has never been done.** "Benchmark capability axes — cost/task,
  wall-clock/task, end-to-end success" has sat undone for the life of the
  project. Not neglect: "success" is `D_α`, and `D_α` is not expressible here.
- **The BONE cluster was found by reading arithmetic, not by running.**
  `SUMMARY.md` §5 records this as a virtue, and it is one. It is also a
  symptom: running produced nothing to read, because a nom run emits
  conformance events and no outcome.
- **A7 could not be dropped.** Distinguishing *stalled* from *unfinished* is a
  statement about trajectory quality, which is `D_α` again.

This also relocates the critique. `CRITIQUE.md` §5 concluded "by its own razor,
nom is failing," pointing at the fold. That was weaker than the truth. The fold
is a defect cluster; **this is a missing hemisphere.** nom can certify that it
does what it says and cannot state what it is for.

**Weaker structure:** the trajectory is an object. A run projects to an
evaluable artifact `τ` — the same store, read as an outcome rather than as a
state — and outcomes are recorded against it as *evidence*, never as authority.
That single change permits verification, benchmarking, progress tracking, harness
search and human review, and forbids none of them; a harness with a search loop
and no evaluable trajectory permits nothing.

nom's `τ` is better than the field's. LLM-as-a-Verifier scores a transcript and
must infer its three coding criteria — specification, output, errors — from
prose. In nom's log they are already structural: the frame, route and stimulus
artifact; the terminal artifact and its kind; receipts, refusals, `driver-error`
and budget events. Meta-Harness's own explanation for beating scalar-reward
search is that its proposer reads raw traces off a filesystem; nom's event log is
a strictly better substrate and is currently unexposed.

### A10, corrected

Building the projection found the claim above **one entity too strong**, and
the correction is worth more than the original.

`verification` is an entity kind — states `pending running passed failed
cancelled`, fields `request work contract evidence reason` — and it is exactly
`D_α` for the request it names. It has been in `domain.sls` the whole time. So
nom *can* state whether a decision completed a task; the claim that `D_α` is
inexpressible was wrong.

What is true is narrower and still damning:

1. **The verdict was never projected.** Until `(nom trajectory)` surfaced
   `(verdicts …)`, no view of a session reported it. It sat in the store,
   correct and unread.
2. **It is caller-supplied and narrow, and its absence is recorded as a
   pass.** A verification answers the question its contract asked and no
   other. A session run without a contract does not yield *no verdict* — as
   this item first claimed — it yields `passed`. `make-default-verifier`
   answers `(verification-contract none)` with `(passed <artifact>
   explicitly-disabled)`, so the entity rests in `passed` and only the reason
   distinguishes it. See A10.1 below; this is the sharper form of the whole
   assumption.
3. **Nothing aggregates it.** One verdict per request, no measure across
   requests, no measure across sessions. `TODO.md` §2 wants cost/task,
   wall-clock/task and end-to-end success *over a set of tasks*; a per-request
   boolean does not add up to one on its own. `(nom ledger)` now does this.
   Two of the three are available: cost/task is real, via the per-request
   attribution a reservation already carries. **Wall-clock/task is not, and
   cannot be** — `event` has a sequence and no timestamp, which is exactly why
   replay is deterministic. What exists is `usage.latency-ms`, the time each
   provider call took, so the ledger reports *provider* time and names it
   that: it excludes every interval spent waiting on an approval, a question,
   a running effect, or an operator. Reporting that sum as wall-clock would be
   the projection lying in the direction a reader most wants.
4. **No suite treats it as a measure.** `runtime-tests` runs a contract to
   check that the *contract machinery* works — a conformance claim about
   verification, not a claim about the work.

### A10.1 — absence of evidence is stored in the evidence field

Found while building the aggregate, and it is the sharpest version of A10
because it is not an omission. It is a positive, wrong entry.

`nom send` defaults to `NOM_VERIFICATION=none`. That is the ordinary way nom
is used. The default verifier answers it:

```scheme
[(equal? contract '(verification-contract none))
 `(passed ,(publish-artifact! …) explicitly-disabled)]
```

and the reducer writes that straight through: `passed?` is `(eq? (car result)
'passed)`, so the `verification` entity rests in **`passed`** and the request
closes `completed`.

The runtime is not wrong to do this. A request with no contract *should*
complete rather than fail, and there is no third resting state for "closed
without being checked" — the vocabulary has `pending running passed failed
cancelled` and none of them means *not attempted*. Given that vocabulary,
`passed` is the least bad answer available at that seam.

But it means **every uncontracted request in every store nom has ever written
rests in `passed`**. Anything reading `entity-state` — a dashboard, a
benchmark, a selector, a future scheduler ranking routes by success — reports
a perfect record over a population that was never checked. The number is not
merely uninformative; it is maximally confident and entirely unsupported, and
it moves in the wrong direction when contracts are *removed*.

This is Bennett's failure mode exactly, and it is worth naming as such. `M_α =
{l : Z_{S_α} ∩ Z_l = D_α}` is an **equality**. Reading `passed` off an
uncontracted request asserts membership in `D_α` on no evidence — a maximally
*specific* claim from an empty observation, which is the error the razor
exists to forbid. "Explanations should be no more specific than necessary";
`unjudged` is the weaker and correct reading, and it is available for free
because the reason field already carries `explicitly-disabled`.

`(nom ledger)` therefore classifies on state *and* reason, keeps `unjudged` as
its own class, and publishes `judged` as a separate denominator so that no
rate can be quoted without it. `scripts/test-cli.sh` pins the end-to-end shape
on a default store: `(judged 0)`, `(unjudged 1)`.

What is **not** repaired: the store still records `passed` for these. The fix
lives in the projection, not in the vocabulary, because changing the resting
state would ripple through request closure for no gain the aggregate cannot
get by reading one more field. The honest statement is that nom's verdict
field is safe to aggregate *only* through a reader that knows about
`explicitly-disabled`, and that this is a property of the vocabulary worth
revisiting if a state meaning "closed unchecked" is ever added.

So the razor was running open-loop not because `D_α` was unstatable, but
because it was **stated, unprojected, unaggregated, and unused** — and,
where it was read at all, read as a pass it had not earned. That is a
better diagnosis: the missing hemisphere is not a vocabulary gap to be filled
with new machinery, it is a fact already recorded that nothing ever read. The
weakest repair is therefore even weaker than first thought — read what is
already there — and items 1–3 above are what remains.

See `research/SYNTHESIS.md` §2–§3.

---

## The root

Strip A1 through A10 and what remains is small:

> **nom is a durable store of suspended computations, over which a strategy
> schedules invocations of oracles, whose outcomes extend the store.**

- *Suspended computation* — a continuation, first-class and addressable.
  Durability is what makes it re-invocable; that is what determinism buys, and
  the only reason to pay for it.
- *Oracle* — anything mapping a request to an outcome. A model, a human, a
  program, a cache, another nom.
- *Strategy* — the higher-order argument. Depth-first with no backtracking is
  the agent loop every other harness hardcodes. Breadth-first is speculation.
  Best-first is search. Same machine.
- *Store* — the event log, and the only thing that must be trusted.

Session, turn, context, fold, lineage, prompt, route, budget, message, and
answer are all policy over that. None is a primitive. Each is currently
structure.

**"Agent" does not appear.** That is the point of the exercise. nom is not a
coding agent that could be generalized; it is a general evaluator that has been
narrowed until only one agent fits. The narrowing is what produced every defect
found this week, and removing it is not a feature — it is a deletion.

---

## What this changes about the plan

The previous starting point — collapse the main line and delegate cells into one
frame notion — survives, but it is A5 and it is no longer first.

Ordered by what unblocks the most:

0. **A10 — the trajectory is an object.** New, and first. It is the weakest
   change available (a projection that forbids nothing) and it is the one that
   gives every later item a way to tell whether it helped. Until it lands, the
   ordering below is an ordering of guesses.
1. **A2 — the oracle is an effect.** Largest deletion, unlocks
   substitutability, and every later item assumes it. Confirmed from outside:
   Cordis/DeepSeek Harness ships exactly this, with the agent loop itself as a
   component (`research/cordis-deepseek-harness.md`).
2. **A5 — plural heads.** Makes stored continuations mean something.
3. **A6 — isolation for re-invocation.** Required by 2, and already available
   in git.
4. **A3 — the prompt is a projection.** Deletes the fold subsystem rather than
   fixing it a seventh time. Independently identified as the highest-leverage
   component in a harness by Meta-Harness, which searches over exactly this seam
   (`research/meta-harness.md`).
5. **A4, A7, A8, A9 — unbundle session, caller, oracle, client.**

A1 dissolves as a consequence of 1 and 4 rather than being addressed.

Everything shipped this week was inside the machinery item 4 deletes. The fixes
were correct. The subsystem should not exist.
