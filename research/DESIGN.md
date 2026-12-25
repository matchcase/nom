# Design: SOTA agent harness — organs, mechanisms, build order

Plan of record for reaching a harness that competes on the axes the theory
says matter. Supersedes PROTOTYPE.md as the active work plan; that document
remains correct about *why* each organ matters. This one specifies *what
to build*, *where it goes*, and *how to verify it*.

Everything is grounded in the codebase as of e32a4f0 (post razor-pass).
File references are from that revision.

## 1. Deciding is an effect

### 1a. Uniform authorization gate

**Current divergence.** Tool proposals flow through validate-tool-proposal
(reducer.sls:2987) then policy decision (policy.sls:1331) then
authorization consumption then effect preparation. Provider calls flow
through provider-prepared (reducer.sls:1196) then route/adapter identity
check then reservation then dispatch. The provider path never consults
the policy rule table, never runs refinement validation on its compiled
request, and never produces a typed rejection — it either prepares or
crashes at the adapter boundary.

**What unifying gains.** A human oracle response must pass the same
validation gate as a model's. Same schema check, same policy consultation.
Otherwise "the human is an oracle" is narration, not architecture.

**Mechanism.** Insert validate-oracle-response between provider completion
and reducer interpretation. For model routes this validates the parsed
response against the route's tool refinements (refine.sls). For non-model
oracles it validates output against the same schema. One procedure:

  validate-oracle-response route response
    -> ok | refusal-reason

Placed in apply-completed-provider before the case dispatch on answer/
tool/question/delegate. Non-model oracles get the same corrective-turn
treatment when they fail validation.

**Scope constraint.** The gate validates structured output (tool_calls,
arguments against refinements) -- NOT reasoning traces or free-text
content, which are model-specific and have no schema to validate against.
For thinking models, reasoning_content passes through untouched (the
pass-back fix at 864d42e handles it).

**Test.** Two runtimes doing the same task, one via callback adapter
returning malformed output, one via well-formed output. Malformed must
receive a structured refusal naming the violated field; well-formed must
complete normally.

**Scope.** One new procedure (~40 lines). No state machine changes.
No new entity kinds.

### 1b. Human oracle adapter

**Current state.** nom_question creates a question entity with an await
record targeting ContinueAfterUser. The drive loop returns control to the
CLI when the question blocks. client-respond! feeds the answer back.
The question/answer pair works -- but only as a provider outcome, not as
an oracle adapter. A provider-outcome question cannot propose tools or
delegate; it can only ask.

**What to build.** A blocking oracle adapter registered like any other:

  make-human-oracle-adapter id impl deployment prompt-fn

When dispatched, it prints prompt-fn(request-bytes) to stderr and returns
(terminal (blocked 'awaiting-human-input)). The runtime records the attempt
as blocked-with-await. When client-respond! arrives, the reducer transitions
the attempt to completed with the human's answer.

**Key insight from the razor.** The await record IS the continuation's
durable shadow. Capturing a Scheme continuation at the question point is
unnecessary -- the await record + resume-provider obligation already encode
"stop here, resume when input arrives." What is new: recognizing that this
works identically whether the input comes from a model, a human, or any
other source.

**Test.** Runtime with model and human adapters on different routes. Task
delegates from model-route to human-route. Model cell completes, human cell
blocks (drive returns), feeding an answer resumes and completes the child,
parent join releases.

**Dependencies.** Delegation (working per fanout tests). Route table must
support multiple oracle kinds (1c below).

### 1c. Oracle registry unification

**Current divergence.** Effect adapters are resolved through the POLICY's
adapter registry (adapter-for, policy.sls:1183): each entry names a tool,
a schema version, an implementation digest, a deployment, containment,
and effects. Provider adapters are resolved through the RUNTIME's adapter
list (runtime-provider, runtime.sls): each entry is a full adapter object
matched by name string. Different registries, different schemas, different
resolution paths.

**What to build.** Extend the policy adapter registry to carry oracle
entries alongside tool entries. Oracle entry shape:

  (adapter <oracle-kind> <schema-version> <implementation-digest>
           <deployment> open ())

Where oracle-kind is model/human/cache/composite. The route provider field
then resolves through adapter-for just like tools. This means route config
changes go through the same CAS mechanism, adapter substitution is audited
through the same execution-binding chain, and swapping cognition is an
adapter registry edit rather than a subsystem replacement.

**Test.** Three runtimes with different oracle kinds on the same task.
All produce structurally identical protocol projections. Swap the oracle
kind between runs; assert only the adapter identity in receipts changes.

**Scope.** Registry schema extension + resolution path unification.
~100 lines in policy.sls + runtime.sls changes.

## 2. Speculative continuations

> **Superseded.** The wrapper was built (`speculate.sls`) and then deleted:
> `THREE-FORKS.md` §2-§6. The surviving half is the mount winder
> (`world-mount!`, `research/MOUNT-CAPTURE.md`); the `call/cc` half was the
> harness nom replaces. This section is the design as it stood before that.

### 2a. The capture primitive

**What exists.** Chez call/cc captures the full machine continuation.
The winder PoC (poc-winder-reentry.ss) confirms: every re-invocation
remounts dynamic-wind winders, so a worktree mount/unmount pair can BE
the winder. No invented frame machinery needed.

**What to build.** A speculative-cell wrapper around a work cell:

  (speculative-cell cell-thunk verifier variants)
    -> promoted-result

Captures escape-K at entry. For each variant: mounts worktree via
dynamic-wind winder pair, runs cell-thunk against that world, checks
verifier. On pass: promote (append batch), unmount, return result.
On fail: unmount, invoke escape-K with next variant index, which
re-enters from the top with everything closed over intact.

**The effect-quarantine rule.** Because reduce is pure and store appends
are atomic batches, branch isolation needs no sandbox entity: fork the
state VALUE in memory, run obligations against the candidate state, let
effects land in the branch worktree, and promote by appending the batch.
Discarded branches leave zero work/outcome events while still recording
spent-token cost evidence.

**Test.** Run a bench environment with K=2 speculative variants. Candidate
1 fails verification; candidate 2 passes. Assert: exactly one work-request
entity exists (the promoted one), exactly one set of receipts exists,
and the discarded variant's tokens appear as cost-evidence only.

**Scope.** One new module (~150 lines). Requires git-worktree platform
operations (~30 lines in platform.sls). No reducer changes for v1 --
the pure-state fork means the reducer sees only the promoted batch.

### 2b. What this enables

Best-of-N selection with shared-prefix economics: N candidates re-entering
the same continuation share G || M(memory_head) byte-for-byte on their
first request, so candidates 2..N bill at suffix cost if the provider
rewards prefix reuse (or free if served from decision-cache). Selection
by mechanical verifier, not by LLM judge -- LaaV's tournament without
the 23% error rate, because nom's D_alpha is exit-code, not logprob.


## 3. Cascade invalidation

**What exists.** The log already carries causal parents on every event.
Fold provenance cites exact ordered source-node IDs. Covered-pin digests
invalidate dependents when a pin changes. Supersession events exist for
proposals and policies. What does not exist: a GENERAL rule that walks
provenance chains transitively.

**Weakest mechanism.** One reducer rule: during any transition that
changes an entity's state to superseded/revoked/invalidated, scan all
context-node provenance lists for references to that entity ID. Mark
matching nodes stale. The stale marking is an entity-state change, not
a deletion -- the raw evidence remains, but the prompt compiler skips
stale nodes.

**Why this is NOT one line of code.** The reverse-dependency index (node
-> nodes that cite it) must be maintained incrementally or computed per
transition. Per-transition scanning is O(all-nodes) per invalidation,
which the scaling suite would catch at 10k entities. An index is a new
projection with maintenance obligations.

**Phased approach:**
- Phase 1: O(n) scan on invalidation transitions only. Correct but slow.
  Acceptable because invalidations are rare compared to reads.
- Phase 2: reverse-dependency projection if measurements show need.

**Test.** Three context nodes A -> B -> C where C cites B in provenance.
Supersede B. Assert C is marked stale. Assert A is unaffected (does not
cite B). Assert fold summaries covering B are also stale via cascade.

**Scope.** ~60 lines in reducer.sls + one new entity field (stale?).
No schema version bump -- additive field.

## 4. Situations written down

**What exists.** Verification contracts already compute D_alpha
mechanically. Assessments record graded judgements pinned to head
sequences. Ledger verdicts refuse to fold unjudged into passed.

**What to add.**
- Environment contracts: each bench/env gets a contract.sexp that IS its
  S_alpha definition -- the set of situations the environment tests.
- VOC progress signal: Spearman correlation over assessment scores
  ordered by head-sequence. Distinguishes stalled from unfinished.
- Trajectory export: shape the event log for external proposers
  (Meta-Harness pattern) so nom's better-than-theirs substrate is usable.

**Scope.** VOC = ~30 lines in trajectory.sls (rank correlation over
assessment entities). Environment contracts = existing machinery applied
per env. Export format = JSON rendering of the trajectory projection.

## 5. Horizons everywhere

Seven horizons exist today. Remaining closed vocabularies:

| vocabulary | module | horizon status |
|---|---|---|
| known-selections | context.sls | published |
| selection requirements | context.sls | published |
| refinement grammar | refine.sls | published |
| tool schemas | policy.sls | published |
| ledger verdict classes | ledger.sls | published |
| step kinds | trajectory.sls | published |
| entity kinds | domain.sls | published |
| **await target types** | reducer.sls | MISSING |
| **provider consumer kinds** | reducer.sls | MISSING |
| **command algebra** | reducer.sls | MISSING |
| **effect containment classes** | policy.sls | MISSING |

Four horizons to add. Each is ~10 lines documenting what the closed set
excludes. No code changes -- documentation obligation only.


## Cross-cutting: environment breadth

Six environments exist. Each takes ~30 minutes. The PI comparison says
scores track breadth as much as depth. Priority environments for SOTA
claims:

1. multi-file-refactor: change an API signature across 3+ call sites
2. implement-from-spec: build a module matching a written interface contract
3. debug-regression: fix a failing test in a codebase with 10+ files
4. data-pipeline: transform CSV to JSON per a schema spec

Each needs only seed/ + instruction.txt + contract.sexp + check.py --
the same shape as existing envs.

## Cross-cutting: native tool_calls wire format

Parked on wip/native-tool-wire branch. Offline-green, live-broken on
thinking models (FIFO drain ordering). The fence-based wire + pass-back
works on v4-flash and is what the benchmark smoke ran against. The
native wire is needed for co-distribution with RL-trained models but
is not blocking the organs above.

---

## Build order and dependencies

| phase | organ | est. effort | blocks |
|---|---|---|---|
| 1a | uniform authorization gate | ~40 lines + test | none |
| 1b | human oracle adapter | ~60 lines + test | 1c |
| 1c | oracle registry unification | ~100 lines + test | 1a |
| 2a | speculative cell (call/cc) | ~150 lines + platform ops | none |
| 3 | cascade invalidation rule | ~60 lines + index | none |
| 4 | VOC progress signal | ~30 lines | assessments |
| 5 | remaining horizons | ~40 lines docs | none |
| -- | environment breadth | ongoing | none |

Phases 1a, 3, and 5 have no dependencies and can proceed immediately.
Phase 1c depends on 1a (the gate must exist before the registry routes
through it). Phase 2a is independent of everything above.

## Review notes (self, post-write)

1. **Oracle substitutability test** (`oracle-substitutability-tests.ss`)
   exists but needs debugging — the model oracle callback has a setup
   issue preventing work-request creation. The fixture and human oracles
   work. This test proves A2 structurally once fixed.

2. **The 1a gate must not validate reasoning traces.** Thinking models
   emit reasoning_content which is model-specific and fieldless from
   nom's perspective. The gate scopes to tool_calls arguments only.
   Free-text content passes through unvalidated (it always did).

3. **PROTOTYPE.md organ 1 has a duplicated paragraph** (A8 recognition
   text appears in both the original and razor-edit versions). Cosmetic;
   both versions are complementary rather than contradictory.

4. **The `stale?` entity field for cascade invalidation is additive**
   and does not require a schema version bump per the closed-schema
   decode rules (domain.sls), which reject unknown fields but tolerate
   missing optional ones. Verify this before implementing.

5. **Environment breadth pipeline**: the env authoring format is already
   standardized (seed/ + instruction.txt + contract.sexp + check.py).
   An authoring CLI that scaffolds a new env from a template would reduce
   the ~30 min per-env cost to ~10 min. Not urgent; noted for later.
