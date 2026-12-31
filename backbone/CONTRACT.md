# Nom headless backbone contract

This document specifies the implementation contract for the headless `nom`
runtime. Persistence, continuations, authority, context folding, provider
accounting, cells, and recovery are core invariants of the state algebra rather
than optional layers. The TUI is separate because it is a client projection of
this API, not part of the trusted semantic boundary.

## 1. Necessary dependency chain

The final effect is:

> A user request can drive verified repository work through one coherent
> identity, survive interruption, retain bounded shared memory, control cost,
> and never execute a built-in effect without an inspectable authorization
> path.

"Inspectable authorization path" has a reader, and the reader is part of the
requirement. It means every built-in effect is reachable only through a chain
whose every link is durable and typed, *and* that where a link is a human
decision, the person is shown the runtime's own validated interpretation of the
proposal (tool, schema, normalized arguments, declared effects, containment)
rather than the model's untrusted account of it. An approval prompt rendered
from the raw proposal satisfies the letter of "inspectable" and inverts its
purpose. `THEORY.md` section 11.9 states this obligation and its limits.

The irreducible dependency chain is:

```text
authenticated idempotent input
  → pure accepted transition
  → atomic events + durable CPS obligations
  → exact provider/tool preparation
  → durable start before external launch
  → typed terminal input
  → one-shot continuation application
  → verification or an explicit unresolved/terminal state
```

The same chain owns recovery, cancellation, folding, delegation, and user
questions. There is no hidden orchestrator with a private copy of “what happens
next.”

The following are required from the beginning because removing one breaks that
chain:

- one authoritative event history and replay projection;
- persistent atomic storage and a rebuildable outbox;
- defunctionalized workflow, await, provider, effect, fold, and join
  continuations;
- exact provider requests, cache attribution, reservations, and total terminal
  paths;
- immutable policy/route generations, with in-flight continuations pinned to
  the generation that owns them;
- typed tool proposals, executable bindings, approvals, authorization,
  preparation, observation, and reconciliation;
- a shared context lineage, exact active-protocol view, onion/gigafolding, and
  raw provenance;
- scope ownership, cancellation, budgets, static routing, cell work, joins, and
  verification;
- deterministic fake boundaries and at least one real provider/tool path.

## 2. Authority boundaries

The source tree is split only at real authority boundaries:

```text
pure/
  canonical data, hashes, domain constructors, reducer, replay,
  context compiler, fold validator, route/policy decisions

store/
  SQLite transaction, sequence assignment, command deduplication,
  exclusive writer ownership, artifacts, outbox indexes

adapter/
  provider transport, repository/process effects, trusted clock,
  credentials, platform containment and cancellation

runtime/
  deterministic obligation selection, start-before-launch protocol,
  asynchronous completion inputs, recovery and watchdogs

client/
  local authenticated command API and headless CLI
```

Only the reducer changes session semantics. Stores do not invent events.
Adapters do not resume continuations. The driver does not authorize effects.
Clients cannot construct verified principals or adapter observations by parsing
untrusted model text.

This is an application authority boundary, not isolation from hostile code
running as the same operating-system user. The packaged CLI trusts its local
operator and filesystem permissions. Embedders that import reducer, store, or
adapter libraries directly are inside the trusted computing base; those
low-level Scheme procedures are not capability-secure against arbitrary code in
the same process. The boundary protects the local operator from untrusted model
output, repository content, stale approvals, duplicate delivery, crashes, and
uncertain effects. It does not protect a database from a same-user process that
can overwrite the database or load privileged libraries.

## 3. Durable input boundary

Every accepted input has:

```text
schema version
session ID
input/command ID
verified principal or trusted adapter identity
canonical payload digest
```

The store binds `(session, input-id)` to the exact identity, schema, and digest
in the same transaction as the accepted result and its event/outbox batch.
Exact retries return the original result. Any mismatch is
`IdempotencyConflict`.

Input families are:

- user commands: message, steering, response, approval, denial, cancellation,
  reconciliation, pinning, budget/policy configuration;
- obligation delivery: compile, provider/effect start, internal continuation,
  verification, cancellation, fold, and join;
- trusted observations: provider terminal result and usage, effect
  observation/indeterminacy, clock sample, watchdog loss, billing evidence;
- administrative recovery and integrity verification.

All public decoded data is inert canonical data. One control datum is limited
to 1 MiB of canonical UTF-8, 100,000 structural nodes, depth 1,024, and 4,096
digits per integer; larger content must use a separately bounded artifact.
Those limits are checked before reader decoding where possible and again during
structural validation. Constructors that establish trusted identity remain
private to their adapters.

Versioned tagged lists are the wire/log representation, not the internal
computation model. Boundary decoders construct immutable records for entities,
events, obligations, validated proposals, and high-arity commands. Projection
tables retain those checked records, and serialization converts them explicitly
back to canonical tagged data. Accessors therefore do not re-parse or re-hash a
durable list on every use.

## 4. Event store

SQLite is the first authoritative store, not a later replacement.

One transaction commits:

- a command/input binding and canonical accepted result;
- one monotonic event batch;
- every outbox row caused by the batch;
- references only to already-published artifacts.

The schema contains sessions, events, input bindings, outbox, artifacts, and
schema metadata. Domain projections are rebuilt from events; optional indexes
must be disposable. SQLite locking establishes one live local writer per
session. A second writer fails closed.

Every event has a session-scoped sequence, stable ID, schema version, cause,
canonical payload, and payload digest. Every obligation ID is derived from its
causing event and ordinal. Consumption is a later event, so the ready outbox is
fully rebuildable.

Artifacts are content-addressed. The initial SQLite artifact implementation
stores bounded bytes transactionally and checks digest plus length before an
event may reference them. A file-backed implementation, if used for larger
objects, must preserve the same publish/hash/sync/install/sync-before-reference
contract without changing domain events.

## 5. Durable CPS algebra

The core owns these one-shot records:

```text
WorkRequest       unresolved logical need + verification + ceiling
WorkAttempt       one bounded try: Running | Completed | Failed | Cancelled
WorkflowCont      Pending | Consumed(Success | Failure | Cancellation)
AwaitRecord       Waiting | Consumed(typed outcome) | Cancelled
ProviderAttempt   Prepared | Started | Completed | Failed
                  | CancelledBeforeStart | CancelledAfterStart | Lost
EffectAttempt     Prepared | AbortedBeforeStart | Started | Observed
                  | InDoubt | Reconciled
FoldRequest       Requested | Generating | Candidate | Activated
                  | Rejected | Failed | Superseded
Join              Waiting(children) | Released | Cancelled
Obligation        Ready | Consumed
```

Allowed await ownership is closed:

- `WorkAttempt + ResumeProvider`;
- `WorkflowScope + ContinueAfterUser`;
- `WorkflowScope + ContinueAfterApproval`.

A work attempt owns at most one waiting await. A workflow continuation contains
explicit success, failure, and cancellation actions. A terminal attempt,
continuation consumption, and successor obligations commit together.

Because a provider may return several tool calls in one turn, an attempt also
carries a durable `pending-tools` queue of calls that have not yet become
proposals. Every identity in the batch is collision-checked when the turn is
applied, and the calls are drained through the single-await dispatcher above.
The queue is durable state but not a record in this algebra: it has no id, no
closure condition, and no entry in the active-protocol projection.
`THEORY.md` section 7.2 records what that costs.

Obligation variants are finite data:

```text
CompileProviderRequest
ProviderDispatch
ApplyProviderNext
ValidateProposal
EffectDispatch
ResumeProvider
FinishWork
RunVerification
ApplyVerification
CancelWork
CancelAwait
CancelFold
GenerateFold
ValidateFoldCandidate
StartChildren
EvaluateJoin
ContinueAfterUser
ContinueAfterApproval
CloseScope
```

Internal obligations are safe to redeliver and deduplicate by ID. Provider and
effect dispatches are never relaunched after `Started`; recovery deliberately
classifies the former as `Lost` and the latter as `InDoubt`.

## 6. Session identity and cells

There is one session identity and one shared authoritative history. Cells are
typed work specializations, not miniature agents with private identities.

Every cell receives:

- the same immutable initialization and active shared memory head;
- a deterministic request-relevant active-protocol view;
- a route-selected tool schema bundle;
- a bounded work stimulus and local tail;
- one explicit continuation and allocation.

Cells publish results, requests, and evidence into shared state. They do not own
private plans or hidden downstream control. Static routing may choose not to
split. When it does split, children and the `All` join are durable; one
`JoinReleased` event names the exact membership and results. Late children
cannot release the continuation twice.

An attempt allocation is conserved across the complete decomposition. A split
partitions only the parent's still-unspent allocation between all children and
the synthesis cell; it does not mint a fresh ceiling per child. Deterministic
weights start with each selected route's pessimistic minimum and distribute
only the excess. Division occurs only when every child route exists in the same
immutable configuration generation, the parent can fund every child plus
synthesis, and the configured split/single pessimistic-cost ratio permits it.
The reducer rejects duplicate, unroutable, underfunded, or non-conserving
decompositions. Session, request, and attempt limits are authoritative checks.

Policy and route replacement is one atomic generation transition. Prior
records become `Superseded` but remain addressable by their existing owners;
new work sees only the active generation. A stale expected generation or a
mixed/incomplete replacement is rejected without a partial update.

Ownership is CPS-shaped inside engines as well: a provider engine owns a live
transport, a tool engine owns a live adapter handle, and the store owns a
transaction. None owns the session computation.

## 7. Context, caching, and onion folding

One parent-linked context lineage contains typed segment references. Raw bytes
live in artifacts; nodes name author, trust, allowed provider roles, schema,
provenance, and canonical segment digest. Bare model/tool output cannot promote
itself into trusted initialization.

Each provider turn compiles:

```text
INIT
  || active lineage path
  || exact pinned constraints
  || deterministic relevant active-protocol view
  || canonical route tool schemas
  || work stimulus
  || short invocation-local tail
```

The compiler records both:

- logical attribution: memory head, compiler version, relevant-protocol digest;
- physical cache identity: provider/endpoint/model/API scope and hash of the
  exact serialized prefix bytes.

Cache telemetry is evidence only. Unknown remains unknown. Reservations assume
a cache miss, so correctness and budget safety never depend on a predicted hit.
Context capacity uses the exact serialized byte length as a conservative,
tokenizer-independent upper bound. Provider-reported token counts are billing
evidence and never authorize a context or fold that exceeds that bound.

Folding is one recursive operation:

```text
fold(lineage, retained-anchor, contiguous protocol-closed nodes,
     causal-frontier, covered-pins, bounded-rebase)
```

It can consume raw nodes, summary nodes, or both. “Gigafolding” is the same
operation over summary-level inputs; only the inputs recurse.

A fold request records the exact source path, source digest, frontier,
compiler/pin-policy versions, covered-pin digest, candidate/source/rebase
bounds, and provider continuation. Generation uses the ordinary provider
attempt path. Activation:

- validates the candidate artifact and provenance;
- proves the source remains the active anchored segment;
- rechecks covered pins but ignores unrelated tail pins;
- preserves a fresh exact active-protocol view outside the summary;
- rebuilds only a bounded exact descendant tail;
- compare-and-swaps the observed active head.

Failure leaves raw history active. Every request ends activated, rejected,
failed, or superseded. Summaries describe historical status at their frontier;
only the current typed projection owns current unresolved state.

The scheduler requests an ordinary fold near the configured fraction of usable
context. When stable summary layers themselves reach the same boundary, it
selects them through the identical fold function. There is no gigafold-specific
state machine.

## 8. Provider protocol and cost

A route selects provider, its exact implementation/deployment/configuration
adapter identity, endpoint scope, model, API format, context policy, tool
schemas, output limit, a conservative price snapshot, split policy, and route
version. Planned work copies that identity from its immutable route generation.
Compilation checks the live adapter for exact equality before rendering or
publishing a request; reopening with the same provider ID but different
configuration therefore fails closed.

Before dispatch the runtime durably stores:

- exact canonical request artifact;
- physical prefix attribution;
- work/fold consumer and single-shot next marker;
- maximum input/output/fixed-charge reservation assuming no cache hit;
- exact provider adapter implementation/deployment/configuration identity.

`ProviderStarted` consumes the dispatch obligation before transport launch.
Every terminal state atomically settles known exposure (or moves unknown loss to
unsettled exposure) and creates exactly one `ApplyProviderNext`.

That continuation is total:

- completed work response → message, proposal(s), delegation, question, or
  terminal work action;
- completed fold response → bounded candidate validation;
- failure/cancellation/loss → explicit terminal work/fold action;
- cancelled owner → suppressed evidence, never reopened control.

Every durable `ProviderAttempt` is single-shot in the reducer: ordinary
work-provider terminal failure closes that attempt's owning work without
creating a second durable attempt. Inside the live OpenAI HTTP adapter,
transient pre-completion wire errors and retryable HTTP statuses (`408`, `429`,
and `5xx` except `501`/`505`) may be retried within that single attempt up to
`NOM_PROVIDER_MAX_ATTEMPTS` total tries (default `3`; `1` disables transport
retries) with bounded jittered backoff (`NOM_PROVIDER_RETRY_BASE_MS`, honoring
`Retry-After` up to 60 seconds). Cancellations, oversized responses,
deterministic `4xx` errors, and post-POST processing failures are never
retried, and only the deciding response is published as evidence. Fold
generation has a separate, bounded durable retry machine because compaction
liveness is necessary for a long-running session: transient failure may create
at most two new fold/provider attempts with recorded backoff, while
deterministic or exhausted failure exposes an explicit principal `retry-fold`
command. A durable fold retry has a new fold ID, provider attempt, reservation,
attempt number, configuration generation, and evidence; it never redispatches a
started attempt.

Prices are integer microdollars per million input, cache-read, cache-write, and
output tokens plus a fixed microdollar request charge. Preparation reserves the
maximum of all input-class rates over the exact request bound, plus maximum
output and fixed charge. Settlement requires
`uncached + cache-read + cache-write = reported input`, recomputes cost from the
stored route, and rejects a mismatched provider-supplied cost. A legitimate
overrun is retained as evidence and exhausts the budget; it is not erased.

Unsettled exposure is not silently released. Billing-backed reconciliation or
an authenticated administrative decision is required.

Usage classes are interpreted by the pinned API protocol, not inferred from
similarly named foreign fields. `openai-chat-v1` reports cache reads through
`prompt_tokens_details.cached_tokens`; compatible
`prompt_cache_hit_tokens`/`prompt_cache_miss_tokens` are redundant partition
evidence and must agree when present. The protocol has no separately billed
cache-construction class, so cache-write is exactly zero and a miss is ordinary
uncached input. Missing or contradictory billable counts leave usage unknown.

The adapter interface supports deterministic fakes and a real
OpenAI-compatible HTTP implementation. Credentials are supplied at launch and
never persisted in request artifacts or ordinary events.

The complete byte-to-domain boundary, tolerated deviations, usage dialects, and
failure matrix are normative in `backbone/PROVIDER_CONFORMANCE.md`. The live
HTTP adapter and delayed adversarial Scheme adapter share one response
interpreter, so the conformance suite does not verify a second implementation.

## 9. Typed tool authority

The complete path exists in the first implementation:

```text
raw proposal
  → parsed
  → semantically validated
  → policy decision
      ├→ denied → ToolRejected
      ├→ exact approval → grant/deny/expiry
      └→ authorized
  → authorization consumed + EffectPrepared
  → exact binding rechecked
      ├→ AbortedBeforeStart → ToolRejected
      └→ EffectStarted → launch exact adapter
           ├→ Observed → ToolResolved
           └→ InDoubt → Reconciled → ToolResolved
```

The execution binding covers session/scope, tool/schema, canonical arguments,
adapter implementation/deployment, broad effects, concrete footprint,
containment, preconditions, and policy version. The approval record additionally
binds allowed principals and a trusted deadline. Approval, authorization,
preparation, and start retain and recheck the same execution digest.

Built-ins are `read-file`, `list-files`, `write-file`, `apply-patch`,
`run-process`, and `git-status`. File reads, listings, and atomic writes are
descriptor-relative on supported POSIX hosts; paths remain workspace-relative
and reject traversal and symlink escape. Writes use exact preconditions,
atomic replacement, and preserve an existing file's mode. Process working
directories are live directory authorities passed into spawn actions rather
than paths resolved again after validation. Patch, process, and Git execution
remain opaque because their complete footprints cannot be proven by this
adapter. An argv process's network flag is declared intent, not enforced
isolation. Capabilities and verified sandboxing are distinguished from path
checks and opaque execution; an unsandboxed command is never described as
contained.

Receipts record the exact binding, canonical arguments (large payloads remain
content-addressed references), declared and observed footprints, before/after
hashes, output artifacts, limits, and idempotency or reconciliation
classification. Callers must not put secrets in process arguments; the
automatic process environment is an explicit non-secret allowlist.

An uncertain external effect is never automatically retried. Safe file effects
reconcile through hashes/idempotency; opaque process effects require an explicit
decision when observation is lost.

## 10. Cancellation, recovery, and fairness

`Cancel(scope)` records the marker and atomically creates deterministic
`CancelWork`, `CancelAwait`, and `CancelFold` obligations for every owned live
record. The marker prevents new task-advancing dispatch while permitting
cleanup, evidence, and reconciliation.

Cancellation and completion compare-and-swap the same owners. Prepared
providers/effects terminate before start; started adapters receive best-effort
cancellation but still publish observed or uncertain terminal evidence. Late
outcomes cannot consume a cancelled await or continuation.

On reopening a locked session, deterministic recovery:

- retains prepared dispatches;
- turns unobserved started providers into `Lost`;
- turns unobserved started effects into `InDoubt`;
- retains every terminal provider's unapplied successor;
- reconstructs cancellation, fold, join, approval, reservation, and outbox
  state;
- never infers completion from missing data.

Recovery is serialized with the driver. It is rejected while an adapter is live
or a conclusive completion is queued; queued evidence must be reduced before
loss recovery can classify the attempt. Runtime artifact publication shares the
same driver/close lock, so closing SQLite cannot race a client publication.

Safety is unconditional inside the stated trusted boundaries. Liveness assumes
the store eventually accepts commits, the driver fairly delivers continuously
ready obligations, and the relevant adapter, watchdog, recovery process, or
human supplies the named terminal input.

## 11. Headless API

The library exposes:

- create/open/close session;
- submit authenticated local commands with idempotency keys;
- drive one step or until externally blocked;
- poll semantic events and ready questions/approvals/reconciliations;
- inspect chat, development, cost/cache attribution, context, and
  active-protocol projections;
- add/remove durable reactions without granting them tool or policy authority;
- atomically replace policy/route configuration generations;
- publish/read artifacts by digest;
- replay and verify the complete history;
- inject provider, verifier, and clock boundaries for embedding and tests.

The CLI exposes the same boundary for scripting. It can initialize a
repository, send or steer a request, resume a session, answer questions,
grant/deny exact approvals, revise immutable configuration, add/remove
reactions, retry a failed fold, cancel scopes, inspect
chat/development/history/context/cost, reconcile in-doubt effects, and run
recovery. It emits a stable canonical S-expression suitable for scripts and
rendering clients.

## 12. Executable conformance

The current conformance suite covers:

- answer and verified repository-edit paths end to end;
- command idempotency and principal/digest conflict;
- every workflow/await branch and crossed-owner rejection;
- provider/effect start crash windows and total successor paths;
- approval binding invalidation, expiry, revocation, and single use;
- traversal, symlink, stale-write, shell-injection, timeout, and output bounds;
- cancellation before/after provider/effect start and late evidence;
- replay equality, outbox rebuild, schema-version rejection, exclusive writers,
  and transaction fault injection;
- artifact digest/length integrity and crash-safe references;
- cache-key separation, unknown telemetry, reservation, lost exposure, and
  reconciliation;
- exact-once prompt rendering across tool resume, user-question resume, and
  cell-join synthesis;
- ordinary onion folds, recursive gigafolds, stale/covered/unrelated pins,
  protocol closure, bounded rebase, raw provenance, automatic transient retry,
  and explicit deterministic-failure retry;
- typed cell decomposition, deterministic `All` join, cost/funding rejection,
  immutable route revisions, cancellation races, and “do not split” routing;
- fake provider malformed/truncated/hung/late outcomes;
- deterministic local OpenAI-compatible HTTP transport, cancellation, malformed
  response, cache-read partition telemetry, protocol-defined zero cache-write,
  transport bounds, and UTF-8 semantic bounds enforced before semantic artifact
  publication;
- 80 adversarial provider-boundary checks over real worker delay/cancellation,
  repeated
  vendor call IDs, omitted authority fields, OpenAI/DeepSeek/unknown usage,
  contradictory telemetry, atomic planned-artifact batch refusal, truncation,
  overflow, 429, 500, and disconnects, all through the production response
  interpreter;
- 10,000-entity append, integrity verification, and cold replay;
- descriptor-anchored process working directories across rename/replacement
  races;
- bundled application startup without a separately installed Scheme runtime,
  including relative symlink chains and PATH invocation.
- a versioned, canonical session-service protocol that preserves one runtime
  across live steering, plus cross-process exclusion of a second session
  writer;
- a two-pane Ratatui render, strict projection decoding, Unicode input/path
  handling, relocated CLI discovery, and packaged noninteractive verification.

`make test-backbone` runs the complete headless suite. `make test` additionally
checks the Rust/Ratatui client, builds the relocatable Chez/Petite plus native
TUI bundle, and executes CLI/TUI workflows through that bundle.
`make package-nom` builds the bundle without running the suite.

Exact paid-provider billing reconciliation and a clean-machine artifact matrix
for every release target remain intentionally outside current conformance. A
credentialed OpenCode Go GLM-5.2 run now covers the live provider-to-effect
path, but local evidence cannot independently prove the provider's external
ledger. The POSIX authority adapter currently targets Linux/macOS libc
interfaces and fails closed elsewhere; Windows support is not inferred from
Chez's own platform support.

## 13. Non-goals of the headless backbone

Only concerns that do not alter backbone semantics remain outside this contract:

- terminal layout, Ratatui widgets, key bindings, colors, and animation;
- remote multi-writer clustering and distributed leases;
- learned routing before static-route evidence exists;
- containment claims for platforms where the required sandbox has not been
  verified.

These are replaceable clients, evidence-driven optimizations, or explicitly
unsupported authority claims, not missing layers in the core architecture.
The repository now includes one such Ratatui client; it remains outside the
headless backbone's trusted semantic boundary.
