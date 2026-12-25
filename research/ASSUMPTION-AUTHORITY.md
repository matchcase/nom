# What assuming may do

`THREE-FORKS.md` §5 calls the ATMS leg "the least ready", and §6 puts it
last: after world positions and promotion, "once the first two share one
shape and the shape has survived contact". They do now, and the shape is
one sentence: **anything a fork must vary has to be a durable position in a
DAG**. Context is a node; a world is a tree oid; assumptions need a third.
`PROTOTYPE.md` §3 narrows what that has to mean — "the ATMS framing was
more specific than necessary ... the weakest sufficient addition is ONE
reducer rule generalizing [cascade invalidation], not a label-computing
engine" — and `entity-kind-horizon` says the missing thing out loud:

> A justification-carrying, retractable belief has no kind, so a
> contradiction can only be appended to.

This answers the questions that gate the kind, the way `FORK-AUTHORITY.md`,
`WORLD-AUTHORITY.md` and `PROMOTE-AUTHORITY.md` answered theirs before their
verbs: what an assumption is, where a cell's assumption position lives, who
may assert and retract one, what a fork may name, and what retraction does.

## 1. The gap, stated exactly

The log already supersedes: a `pin` is replaced by `superseded-by`, a
`route` is superseded, a fold request is superseded by the next. It already
cascades: `provenance-stale?` (`context.sls`) marks a node stale when the
attempt that authored it ended negatively, `drop-stale` filters it from the
compiled path, and `covered-pins-stale` refuses a fold whose cited pins have
moved. That is truth maintenance of a kind.

What the log cannot hold is a **premise**: a proposition a cell reasons
*from*, which is defeasible, which different cells may hold differently at
the same time, and whose retraction reaches what was built on it. A pin is
the wrong shape for this. A pin is a constraint on the work, injected into
every prompt in its scope; it says "obey this". An assumption says "suppose
this", and two cells that suppose different things must be able to run at
once — that is the entire reason assumptions are the third fork.

So the gap is not a label engine. It is a kind, a position, and one cascade
rule. Everything else is deferred on purpose.

## 2. What an assumption is, and what it is not

**Is:** a durable, retractable proposition held as a premise. Fields:
`scope`, `proposition` (an artifact reference; the store never reads its
bytes), `author`, `state` (`held` or `retracted`), `reason` (also an
artifact reference, `#f` while held; the principal's reason once
retracted).

**Is not a pin.** A pin is global to its scope and injected into prompts;
its lifecycle is `active`/`superseded` and its job is to constrain work. An
assumption belongs to a *position* a cell occupies, is not injected
anywhere by itself, and exists precisely so two cells can occupy different
premises at once.

**Is not a receipt.** A receipt records that something happened, and the
log is correct to never doubt it. An assumption can be wrong, and the log
must be able to say so — which is the one thing the horizon says no kind
can do.

**Is not a `(fact ...)` event.** Facts in the reducer are replay and
bookkeeping payloads (`init` occurred, a provider outcome arrived late);
they carry no author, no authority and no defeasibility.

**Never data with meaning the store interprets.** Like assessment scores
and criteria, the proposition is an artifact whose bytes the store never
reads: it asserts who assumed what, under which scope, when, and whether
it still stands. It never evaluates the claim.

## 3. The position: an environment

An **environment** is a position in the assumption DAG:

    (environment ID PARENT ASSUMPTIONS)

*assumptions* is a set of `assumption` ids held together; *parent* names the
environment this one extends, or `#f` for the empty root every session
starts in. The position is a set, but its identity is an id, which is what
lets a fork name it.

`work-attempt` gains `environment` beside `lineage` and `world` — the triple
`THREE-FORKS.md` §3 describes:

| fork | what differs | position | the field |
| --- | --- | --- | --- |
| context | the record the cell compiles | a context node | `lineage` |
| world | the filesystem it acts on | a tree oid | `world` |
| assumptions | the facts it believes | an environment | `environment` |

The default is the caller's environment, exactly as `world` defaults to the
session's workspace and `lineage` to the caller's frame. A session that
never assumes anything runs in the root environment and nothing changes.

**A fork may name one.** Three legal moves, and no others:

1. **Inherit** — no argument, the caller's environment.
2. **Name** — an environment id the session's log records, the same
   authority rule a world follows: a position this session made.
3. **Extend** — a child of the caller's environment that adds assumption
   ids the session already holds. The fork transition creates the
   environment; additions must be `held`, and duplicate or unknown ids are
   refused.

A fork may never *mint* an assumption: additions cite premises a principal
already asserted. And it may not subtract. A fork that wants fewer premises
must name an environment that lacks them, which exists only if the log
records one — which is what retraction is for.

## 4. Retraction, and the one cascade rule

**`retract` transitions, and records why.** The assumption moves from
`held` to `retracted` with `reason` set. Nothing is deleted; the log's
append-only rule holds, and the reason is a durable field because the
entity outlives the event that changed it.

**The cascade.** The rule `PROTOTYPE.md` §3 asked for is the generalization
of `provenance-stale?` with the environment as the link:

> A context node authored by a cell whose environment contains a retracted
> assumption is stale.

The link is a tagged field — the author's `work-attempt.environment` — for the
reason the existing cascade gives: free-form `provenance` citations
cannot be trusted for kind dispatch, and attempt ids are bare digests.
`drop-stale` already filters such nodes from every compiled path, so the
model stops seeing conclusions built on a premise that fell. An
effect-attempt names its cell in `work`, and a join-return node names the
join whose `parent-attempt` is the caller, so both resolve to the authoring
cell; a fold summary is authored by a fold generation rather than a cell,
and §8 defers walking its provenance.

**An inconsistent cell refuses to compile.** A cell whose environment
contains a retracted assumption has no consistent basis for new work.
Compilation refuses it with `assumption-retracted`, naming the assumption
and the environment, rather than quietly amnesing the nodes the cascade
dropped. The state is legible; a principal forks onto a consistent
environment or retracts nothing. The cell's history stands — retraction
governs the future, which is the only thing an append-only log can govern.

**Labels defer.** There is no nogood propagation, no clause engine, no
automatic contradiction detection between two held assumptions, and no
belief-level justification. `PROTOTYPE.md` §3's sentence is the whole
policy: "Labels defer until a situation demands them." When one does, the
environment DAG and the author link are what a label computation would
read; nothing here forecloses it.

## 5. Authority

- **`assume` and `retract` are principal commands.** Premises are the
  ground other cells reason from; asserting one is exactly the kind of act
  `command-algebra-horizon` says needs its own authority path, and
  retracting one is a decision, not a computation. Both refuse a
  non-principal identity, validate ids and scope, and refuse duplicates.
- **Scope is the session.** An assumption is a session fact like a pin, not
  a budgeted resource like a cell. It costs a row.
- **A cell may not assume silently.** A model that finds itself believing
  something must ask for the premise or fork onto one; it cannot mint one.
- **A fork selects and extends only.** §3's three moves, validated against
  the log.

## 6. What does not change

- **Budget, verification, cancellation.** As `FORK-AUTHORITY.md` §1, §3, §4:
  an environment changes what a cell reasons from, not who pays for it.
- **Context and world inherit unchanged.** The child gets the caller's
  environment by default (a call reasons from its caller's premises),
  beside the caller's world and its own frame.
- **No disk, no mount, no cleanup.** An environment is rows. There is no
  `release-environment!` because there is nothing materialised to release;
  that is the whole advantage of the position being the durable thing.
- **No new horizon item is opened.** The entity-kind horizon's first class
  becomes expressible for beliefs: a premise can now be recorded and
  retracted. An arbitrary earlier *observation* still cannot be retracted,
  and should not be — a receipt is a record of what happened. The horizon
  text should be edited to say that precisely, and the vocabulary
  cardinalities pin the movement (entity kinds 28 → 30; principal commands
  20 → 22).

## 7. The first increment

1. **The kinds.** `assumption` (`held`/`retracted`) and `environment`
   (immutable; created once), the root environment at initialize, the
   terminal-state and legal-transition tables, and the vocabulary pins.
2. **The commands.** `assume` and `retract`, principal-only, with typed
   refusals: `unknown-assumption`, `duplicate-assumption`,
   `assumption-not-held`, `invalid-assumption`, `invalid-retraction`.
3. **The position.** `work-attempt.environment` (schema bump), default the
   caller's, inheritance through delegation and forks, and the third
   `fork-context` argument with §3's three moves.
4. **The cascade.** `provenance-stale?` reads the author's environment;
   compilation refuses a cell in an inconsistent environment with
   `assumption-retracted`.
5. **The checks.** §9, each break-tested against the rule it names.

## 8. Deferred, named so it is not silently dropped

- **Per-node justification.** A node's justification is its cell's whole
  environment. A finer grain — this node depended on assumption A and not B
  — would make retraction surgical; it is not needed to make retraction
  sound, and it is not built.
- **A fold summary's provenance.** A summary node is authored by a fold
  generation, not a cell, so the cascade does not taint it even when it
  summarises nodes built on a premise that later fell. Walking a summary's
  provenance to the cells it folded is the same per-node justification this
  list already defers, and is not built.
- **Contradiction between two assumptions.** Two held premises may be
  jointly inconsistent. The principal retracts one; the store does not
  detect it, and cannot, because the proposition is opaque.
- **Label computation and nogood environments.** §4's deferral.
- **Removing an assumption from a position.** Only retraction, which is
  session-wide, or naming an older environment. A per-position retraction
  is a different authority question and is not asked.
- **Assumptions justified by evidence.** The environment DAG could also
  track beliefs supported directly by receipts.
- **The ledger tie-in.** `PROTOTYPE.md`'s ATMS-on-the-ledger reading: an
  outcome is a belief under an environment. Not built; the pieces named
  here are what it would read.

## 9. Break-tested checks owed

- An assumption is a durable premise: `assume` records `held`, a duplicate
  id is refused, a non-principal is refused.
- `retract` supersedes rather than deletes, and `retract` of an unknown or
  already-retracted assumption is refused.
- An environment's additions must be held assumptions; an unknown or
  duplicate id is refused, and a fork may not name an environment the log
  does not record.
- A child inherits its caller's environment; a fork that extends it creates
  a child environment whose parent is the caller's.
- A context node authored under an environment containing a retracted
  assumption is stale, and a cell compiling under one is refused
  `assumption-retracted` while its history remains.
- A cell that never assumes anything runs in the root environment and every
  existing check still passes.

## 10. Live evidence

Run against DeepSeek (`deepseek-v4-flash`,
`https://api.deepseek.com/v1/chat/completions`) on 2026-09-21:

1. a session ran one turn to completion (3070 input / 132 output tokens,
   3334 µUSD);
2. the principal assumed `assumption:live`;
3. a fork extended the root with it
   (`NOM_FORK_ENVIRONMENT='(extend "assumption:live")'`), creating
   `environment:5a1e9ac0…`, and ran its own turn to completion under it
   (3409 input / 64 output tokens, 2155 µUSD);
4. the principal retracted the premise;
5. a fresh fork naming that environment was accepted, and its provider
   compiled to

   ```
   (failed (compile
            (assumption-retracted
             "assumption:live"
             "environment:5a1e9ac0a2491e8340512695e0529a346cb33a59d38da05e0ed68ce4782f111a")))
   ```

That is the whole cascade observable at the wire: the premise falls, the
environment that held it is refused, and the refusal names both. The
extension, the named environment, and the refusal all crossed a real
provider and a real store.

