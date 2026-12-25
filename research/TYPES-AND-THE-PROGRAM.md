# Typed tool programs and revisable beliefs in nom

Read after `THE-STACK-NEVER-POPS.md`. This compares nom with a research
prototype that combines a typed tool-call IR with an assumption-based
truth maintenance system (ATMS).

## Two gaps in nom's published horizons

For each closed vocabulary, nom publishes a horizon describing what it
cannot express. Two horizons explain the differences here.

**`refinement-horizon` (refine.sls).** Both designs use a closed grammar
of argument refinements. The prototype has six kinds with componentwise
subtyping. As nom's horizon puts it, "There is no predicate language, no
regex engine, and no SMT step; new constraint shapes are new kinds or
named patterns."

What nom's horizon says it cannot express:

- `flow-taint-across-proposals` — "A value read by an earlier effect and
  reused as an argument in a later proposal carries no recorded taint."
  This requires **Taint**.
- `brands-beyond-fields` — "Nominal identity is the argument set's field
  names; no value carries a brand tag across proposals." This requires
  **Brand**.

Of the prototype's six kinds, nom has four (enum via named patterns, range,
length, pattern) and its horizon names the missing two.

**`entity-kind-horizon` (domain.sls).** The original horizon recorded a second gap.

> A justification-carrying, retractable belief has no kind, so a
> contradiction can only be appended to.

*Update, after this was written: the `assumption` kind landed, so the belief
half of that absence is answered — see `ASSUMPTION-AUTHORITY.md`. The
argument below is unaffected: a value still has no term in which to flow.*

nom's store is append-only facts. It could say what happened; it could not
say an earlier fact was *wrong* — which is what the `assumption` kind, and
the environment link still landing, now answer.

## Why the two missing kinds are missing: it is the wire, not the types

Both absent kinds are properties a value must carry *from where it was
produced to where it is consumed*. nom cannot track that, and the reason is
not its type system. It is that **nom's values do not survive the trip**.

`write-file`'s `content` is decoded as `(json-required-string object
"content")` and published as a fresh artifact. So a model that reads a file
on turn 1 and writes it back on turn 3 does not *reference* the value it
read — it retypes the bytes, and nom publishes a new artifact with no link
to the old one. Two proposals, no shared identity, nothing for a brand or a
taint to ride on.

That is a consequence of single-step tool calling. One action per turn means
every value round-trips through the model's output, and identity is lost at
every hop.

## What PTC changes

Programmatic tool calling — the model emitting a *program* that composes
tool calls rather than one call per turn — dissolves this. In a program the
value is a **binding**:

    (let ([c (read-file "a.txt" 4096)])
      (write-file "b.txt" c 4096))

`c` never crosses a proposal boundary; it crosses a `let`. A brand or a
taint on it is an ordinary typing judgement inside one term, checkable
before anything runs. **The two kinds nom's horizon says it cannot have are
exactly the two that need the program instead of the turn.**

This also explains why nom got four of six for free: enum, range, length and
pattern are properties of a *literal argument*, which survives one turn
intact. Brand and taint are properties of *flow*, and nom has no term in
which flow is expressible.

## Durable execution of tool programs

PTC is not new — prime-agent runs an IPython RLM, and the prototype
has the LLM emit a typed IR. Both leave a gap in
**durability of the program in flight**.

An IPython program with tool calls is a computation with suspension points
living in a process. Kill the process and the computation is gone; there is
no record of where it was or how to resume it. That is the same limitation
C-stack systems have and Lisp machines did not.

nom already defunctionalizes suspension points into a durable log. A work
attempt is a frame, an effect is a suspension, `workflow-cont` is a stored
continuation, `recover` re-invokes one after a crash, and replay is
deterministic so a stored continuation is re-invocable rather than merely
readable. A PTC program whose tool calls are nom effects **is** a
continuation in exactly the sense nom already stores.

So the trade is legible in both directions:

| | has | lacks |
|---|---|---|
| Typed tool-call IR | typed program, six kinds, checked before execution | durable in-flight computation |
| ATMS | justified revisable belief, ATMS worlds | a harness to be the agent of |
| nom | durable re-invocable continuation, four kinds, authority and budget | the program; the two flow kinds; retraction |

## The fork appears three times

Worth noticing because it suggests the shapes are the same shape.

- **An ATMS** can fork a *belief* context by adding assumptions. Multiple
  consistent worlds can coexist.
- **nom's world forks** name a *world*: `(fork-context NODE WORLD ...)`
  mounts a position the session's log records, and promotion decides which
  outcome wins. (The `call/cc` driver that first exercised worktree forks is
  deleted; `THREE-FORKS.md` §2.)
- **nom's frames**, as of this session, fork a *context*: a delegated cell
  gets its own lineage and the caller keeps only the result.

Three forks of one idea — assumptions, filesystems, contexts. If they are
the same operation at different levels, the harness should express it once
and take the level as an argument, rather than growing a third mechanism
when the ATMS lands. That is the prediction to test before building
anything.

## Order of work this implies

1. **PTC first.** It is the enabler, not a feature: without a program there
   is no term for a brand or a taint to live in, so the two missing kinds
   cannot be added in any order but this one. It is also the change nom is
   unusually ready for — the model already emits canonical S-expressions, so
   a program is a datum, and the tool vocabulary is already refinement-typed
   per call.
2. **Then Brand and Taint**, which become ordinary additions to a grammar
   that already exists, and let the refinement horizon be restated with two
   fewer things it cannot say.
3. **Then the ATMS**, against the fork question above rather than as a new
   subsystem.

The risk to watch is the one this repository keeps rediscovering: each of
these is easiest to build as machinery beside what exists. PTC as a new
response kind beside `tool`; taint as a new field on proposals; the ATMS as
a new entity with its own tables. If any of them needs that much, it is the
wrong shape, and the frames change is the standard — one hardcoded constant
became an argument and a subsystem's job disappeared.
