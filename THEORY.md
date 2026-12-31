# Nom: Theory of a Cache-Native Continuation Runtime

## Status and scope

This document describes the theory and implemented architecture of `nom`'s
headless runtime. The complete backbone now exists as a Chez Scheme library,
SQLite store, provider/effect runtime, and command-line client. The exact
executable boundary is specified in
[`backbone/CONTRACT.md`](backbone/CONTRACT.md); this report explains why that
boundary has its present shape.

The user interface sits outside the headless backbone's semantic authority
boundary: the repository ships a two-pane Ratatui TUI (`src/`) alongside the
CLI, and both consume projections over the same durable session store without
giving any rendering library authority over state. The core exposes chat and
work projections, approvals, questions, cancellation, and inspectable cost and
cache state without depending on Ratatui or any other UI crate. Token-by-token
streaming presentation remains a client concern, while emoji reactions are
stored as durable relationship metadata (`react`/`unreact`) so every client and
replay sees the same chat view, without granting tool, approval, or policy
authority.

The design has two complementary inspirations. Its stronger formal inspiration
is continuation-passing style (CPS): the remainder of a computation is made
explicit, so work can suspend, branch, resume, and compose without depending on
an implicit manager-owned call stack. Its organic inspiration is one coherent
identity expressed through many specialized, temporary computations, like
differentiated cells in a multicellular organism.

Neither inspiration is an implementation template. CPS is a family of
programming transformations, not a ready-made agent runtime; biology is neither
a specification nor a constraint. Both are valuable because they point toward
explicit control state, shared inheritance, local specialization, bounded
authority, and coordination without a permanent managerial intelligence.
Wherever either analogy conflicts with correctness, observability, security, or
the economics of model APIs, the engineering requirements win.

Some explanatory examples use Rust-like algebraic data types because they are
compact notation for closed variants. The implementation uses immutable
canonical Scheme data, guarded constructors, explicit validators, pattern
dispatch, and proper tail-recursive loops. Section 16 records the completed
language decision rather than leaving it hypothetical.

## Executive summary

`nom` is one persistent session identity with many ephemeral work executions.
Those executions are not independent assistants with their own personalities or
goals. They are bounded computations over selected views of shared session
state. Architecturally, the runtime is closer to a durable, defunctionalized CPS
machine than to a supervisor agent with subagents: pending control flow is
represented as typed data, and a completed or suspended execution advances an
explicit continuation.

Four subsystems form the backbone:

1. **Authoritative state:** an append-only event log and content-addressed
   artifact store record what happened, why it happened, what work remains
   durably obligated, and what evidence was produced.
2. **Context management:** one persistent shared lineage, exact current-state
   pinned and request-relevant protocol views, and local suffixes represent
   reusable prompt content, checkpoints, active protocols, and onion-folded
   summaries.
3. **Continuation-oriented work:** short-lived work units inspect state,
   propose changes, validate results, or communicate with the user. Their next
   steps are explicit durable continuations rather than an implicit
   manager-owned call stack.
4. **Authority:** model output is only a proposal. Typed validation, policy,
   capabilities, transactional preconditions, and receipts mediate every
   effect.

Prompt caching is an important optimization across these systems, but it is not
the source of identity or correctness. A session remains the same session if a
provider evicts its cache, if a model changes, or if the process is restarted.
The provider cache is disposable. The event log and session identity are not.

Onion folding is the context-compaction strategy. When a conversation reaches a
configurable token boundary, `nom` selects a protocol-closed contiguous lineage
segment after an explicit retained anchor and summarizes it asynchronously. New
activity continues verbatim, while unresolved questions, approvals, and effects
remain in the authoritative active-protocol projection and are selected into
fresh exact views for relevant work. The resulting summary replaces only the
selected segment before the untouched tail. Further summaries form stable
layers. When summary nodes themselves become large, the same anchored fold
operation consumes them recursively; "gigafolding" names this change of input,
not a new subsystem. Raw history is retained; folds are derived indexes, not
destructive replacements.

The resulting system is testable without a paid model or terminal. Deterministic
scripted and callback providers exercise the same runtime as the real
OpenAI-compatible transport; temporary repositories and SQLite databases
exercise actual persistence, effects, recovery, and asynchronous folding. Pure
reducer tests require neither network nor repository effects.

Chez Scheme is the selected backbone language. The completed language
experiment is preserved in repository history rather than maintained as a
second build. The consumer bundle carries Petite and the compiled application,
so users do not install Chez. The shipped two-pane TUI is written in
Rust/Ratatui, though any client consuming the same boundary could use another
language; UI language is not a backbone criterion. Release
support remains target-specific: the current authority adapter is POSIX and
does not infer Windows support merely because Chez itself runs there.

## 1. Goals

The headless runtime should satisfy the following goals.

### 1.1 One coherent identity

The user interacts with `nom`, not with a visible hierarchy of manager agents
and subagents. Internal work may be concurrent and specialized, but it belongs
to one durable session and one user relationship.

### 1.2 No cognitive bottleneck by default

No permanent "giga-agent" should be required to understand the whole repository,
hold the authoritative plan in private context, delegate every task, and merge
every result. Plans, needs, results, and disagreements should exist as shared,
inspectable state.

This does not prohibit planning or temporary hierarchy. A work unit may produce
a plan, break a problem into dependencies, or coordinate a bounded operation.
The prohibition is against making one opaque model conversation the permanent
owner of system state and progress.

### 1.3 Explicit, durable control flow

Suspension, resumption, branching, joining, failure, authorization, and waiting
for user input should be represented as typed durable state. Work that must
happen after a committed transition is a durable obligation, not a transient
return value. A provider call must not be the only place that knows what should
happen next.

### 1.4 Cache-native execution

Shared prompt prefixes should be canonical, identifiable, and reusable.
Specialized work should normally be expressed as a small suffix over a shared
prefix rather than as a completely restated prompt. Routing must account for
cache warmth and cache prices, not merely advertised uncached token prices.

### 1.5 Loss-aware, non-blocking compaction

Context compaction should preserve recent details, causal structure,
constraints, provenance, and access to raw evidence. Summary generation may run
concurrently with later interaction; it must not occupy the serialized reducer
or prevent the session from accepting new commands. Candidate activation may
enter the reducer only with enforced source and tail-rebase bounds.

### 1.6 Bounded and typed effects

Models may propose operations, but they cannot directly exercise authority.
Every built-in effect passes through parsing, semantic validation, policy
authorization, and execution with an auditable receipt.

### 1.7 Deterministic recovery

Given the same durable records, reducers must reconstruct the same session
state. A crash must not leave ambiguous authorization consumption, partially
activated folds, or ownerless pending control or dispatch work. When an external
effect may have occurred without a committed observation, recovery must record
an explicit `EffectInDoubt` state rather than pretending to know success or
failure.

### 1.8 Provider independence

The logical context lineage, work model, and authority system must not depend on a
single provider's cache implementation or message format. Provider adapters may
optimize the physical request while preserving the same logical semantics.

### 1.9 Inspectability

Any client UI must be able to answer:

- What is `nom` doing?
- Which user message or event caused this work?
- What context did a work unit receive?
- Which model was used, and why?
- Which cache prefix was reused?
- What did the operation cost?
- What changed?
- Which policy authorized it?
- Exactly what am I authorizing when I approve this?
- What remains uncertain or unresolved?

These questions must be answerable from core state rather than reconstructed
from terminal output. The approval question is stricter than the rest: its
answer must come from the runtime's validated interpretation of a proposal, not
from the model's own rendering of what it intends to do. Section 11.9 states
that requirement.

### 1.10 Installability and adoption

The implementation is useful only if people can install and trust it. End users
must not be required to install the host-language toolchain or runtime
separately.

The release process should eventually produce self-contained, signed artifacts
for at least:

- Linux x86-64 and AArch64;
- macOS x86-64 and Apple Silicon;
- Windows x86-64, with Windows AArch64 evaluated from real demand.

Package-manager formulas are distribution conveniences, not runtime
dependencies. A clean-machine installation, first-run success, startup time,
artifact size, update path, and uninstall behavior are product metrics.

## 2. Necessity rule and non-goals

Simplicity is an architectural constraint. A component belongs in the backbone
only when there is a clear causal chain from it to a verified terminal outcome
and removing it would break correctness, safety, recovery, observability, or
acceptable cost for a concrete task class.

The common effectful path is:

```text
user intent
  → durable command
  → bounded work, explicit control state, and durable successor obligation
  → prepared, started, and terminal provider attempt
  → model proposal
  → validation and authorization
  → prepared/started external effect
  → observed or reconciled outcome
  → verification
  → user-visible completion
```

Some requests skip parts of this path. The diagram is a dependency test, not a
requirement to route every answer through every subsystem. When a proposed
engine, state type, cache layer, role, or policy cannot name the failure caused
by removing it from a real path, defer it. Convenience alone belongs in an
adapter; speculative generality does not belong anywhere yet.

The following are explicitly not goals of the theory:

- Reproducing biological systems or biological terminology exactly.
- Translating CPS mechanically into a graph of serialized Rust closures.
- Maximizing the number of concurrent model calls.
- Eliminating all centralized software components. Deterministic coordination
  is useful; an opaque cognitive monarch is the problem.
- Treating emergent behavior as a substitute for explicit invariants.
- Proving that a model's intention is correct.
- Making arbitrary shell execution safe through Rust types alone.
- Depending on a provider cache for persistence or correctness.
- Preserving every model-generated token in active context.
- Exposing hidden chain-of-thought. The durable record should preserve
  decisions, proposals, evidence, and outcomes.
- Specifying the TUI layout, styling, or input model.
- Supporting every model provider or external tool protocol in the first
  implementation.

## 3. Inspirations and formal model

### 3.1 Continuation-passing style

In direct style, a computation calls another computation and relies on an
implicit call stack to remember what happens after the callee returns. A
manager-agent architecture reproduces this pattern poorly: the manager asks a
subagent to work, retains the real plan in its private context, waits for a
prose response, interprets it, and decides what happens next.

CPS makes "what happens next" explicit. A computation receives or references a
continuation and passes its outcome to that continuation rather than returning
to a hidden caller. This suggests a better harness architecture:

- A work contract has one explicit terminal successor, and the terminal outcome
  carries success, failure, or cancellation.
- A tool proposal suspends model execution and transfers control to an effect
  handler.
- A tool outcome consumes a provider-target await record and creates the next
  provider-turn obligation.
- Waiting for authorization or user input is a durable suspension, not a model
  process held open in memory.
- When a route selects parallel work, it creates explicit typed branches and an
  explicit `All` join under one conserved allocation.
- Cancellation and supersession act on explicit pending control state.
- A crash can reconstruct pending work because the continuation is data.

`nom` should not attempt to serialize arbitrary Rust closures or provider
internals. Instead, it should use **defunctionalization**: represent the finite
set of durable control shapes as versioned enums and records referenced by
stable IDs.

Two related control concepts must remain distinct:

```rust
enum WorkflowContinuation {
    OnWorkOutcome {
        request: WorkRequestId,
        on_success: WorkflowActionId,
        on_failure: WorkflowActionId,
        on_cancel: WorkflowActionId,
    },
}

enum WorkflowAction {
    Verify { request: WorkRequestId, contract: VerificationContract },
    CloseRequest { request: WorkRequestId, outcome: WorkTerminalOutcome },
    ReportJoin { join: JoinId, child: WorkAttemptId },
}

struct AwaitRecord {
    id: AwaitRecordId,
    owner: AwaitOwner,
    awaited: AwaitedInput,
    target: AwaitTarget,
    created_by: EventId,
    state: AwaitState,
}

enum AwaitOwner {
    WorkAttempt(WorkAttemptId),
    WorkflowScope(Scope),
}

enum AwaitTarget {
    ResumeProvider {
        prior_turn: ProviderAttemptId,
        transcript: DurableArtifactId,
    },
    ContinueAfterUser {
        on_response: WorkflowActionId,
        on_cancel: WorkflowActionId,
    },
    ContinueAfterApproval {
        on_grant: WorkflowActionId,
        on_deny: WorkflowActionId,
        on_cancel: WorkflowActionId,
    },
}
```

The workflow continuation contains an explicit branch for success, failure, and
cancellation. `Retry` names the deterministic, versioned policy whose limits it
uses; no reducer is allowed to invent an unstated failure branch. An
`AwaitRecord` says both what durable outcome is awaited and which cancellation
domain owns the suspension. A running work attempt owns provider-turn
suspension; a workflow scope owns a wait created after a work attempt has
already terminated. `ResumeProvider` constructs the successor to an interrupted
model turn. `ContinueAfterUser` and `ContinueAfterApproval` allow ordinary
workflow or validator code to wait without inventing a provider attempt. A work
attempt has a workflow successor before it runs; an await record is created
only when a computation suspends.

The exact variants will evolve. The central requirement is that neither the
next workflow transition nor the state needed to resume a suspended computation
is known only to an ephemeral model context.

The small-step interfaces are conceptually:

```text
apply_workflow(state, workflow_continuation, terminal_outcome)
    → TransitionBatch

resume_await(state, await_record, awaited_outcome)
    → TransitionBatch
```

This is not pure textbook CPS. Real model providers do not expose their
internal continuations, and an LLM response cannot be resumed at an arbitrary
token as if it were a native function. `nom` is best described as a
**continuation-inspired durable workflow interpreter**. Its delimited
application-level suspension points occur at observable boundaries: model turn,
tool proposal, approval, tool outcome, user response, validation result, and
fold completion.

### 3.2 Multicellular inspiration

The multicellular metaphor contributes complementary intuitions:

- One identity can support many simultaneous specialized processes.
- Local processes need only partial information.
- Shared rules can be expressed differently in different situations.
- Resource limits and termination are essential to system health.
- Results can enter shared state without reporting through a single manager.
- A local process should not automatically possess session-wide authority.

The metaphor must not be treated as an isomorphism. Several biological
properties would be actively unhelpful if copied:

- Biological cells do not provide deterministic replay.
- Biology does not expose typed, transactional authority boundaries.
- Cells do not choose between API providers based on marginal cache cost.
- Biological memory is not an immutable, content-addressed event history.
- Uniform inheritance can create correlated errors; software can deliberately
  construct independent or adversarial views.
- Living systems accept mutation, waste, and stochastic failure rates that
  would be unacceptable for repository modification.
- Biological signaling is not a reason to avoid a simple queue or deterministic
  reducer when that is the clearest mechanism.

### 3.3 Where the inspirations converge

CPS and the organic metaphor point to the same useful shape from different
directions:

- Identity and control state belong to the whole session, not to a permanent
  worker.
- Temporary computations inherit shared state and receive a bounded local
  stimulus.
- Their outputs continue a larger computation rather than becoming prose
  reports to a sovereign caller.
- Specialization is a choice of context, capability, and continuation, not the
  creation of a new social identity.
- Suspension and termination are normal states.
- Shared history can be structurally reused rather than copied.

The formal model is therefore:

> A `nom` session is a durable identity, authoritative event history, and graph
> of explicit continuations. Ephemeral work units operate on selected context
> views, publish proposals and evidence, and advance durable control state under
> one deterministic reducer.

### 3.4 Engineering vocabulary

The implementation should generally use engineering terms:

| Inspiration | Engineering term |
| --- | --- |
| Organism | Session/runtime |
| Identity or DNA | Session identity and constitution |
| Cell | Work unit or inference execution |
| Signaling | Events and state transitions |
| Continuation closure | Workflow continuation or await record |
| Continuation invocation | Outcome-driven state transition |
| Memory/environment capture | Context-view reference |
| Membrane | Policy and containment boundary |
| Apoptosis | Cancellation and bounded termination |

Metaphorical names may be useful in product language, but core types should say
what they do.

## 4. Five layers of state

The design depends on separating five layers that coding harnesses often blur
together.

### 4.1 Authoritative event history

The event log records accepted facts about the session:

- user messages and semantic steering;
- work requests and their causal parents;
- cancellations and completion;
- durable obligation creation and consumption;
- tool proposals, authorization decisions, effect attempts, and outcomes;
- artifact publication;
- fold requests and activation or rejection decisions;
- provider requests, attempt states, reservations, and usage reports;
- relevant constitution, policy, context-head, compiler, and schema changes.

Events are immutable. Corrections are represented by later events that
supersede, revoke, or qualify earlier events.

### 4.2 Artifact storage

Large or reusable values are stored as content-addressed artifacts:

- command output;
- file snapshots and diffs;
- test reports;
- search results;
- model responses;
- fold summaries;
- structured plans;
- diagnostics and traces.

Events refer to artifacts by digest. This keeps the event stream compact while
retaining exact evidence.

### 4.3 Replay projection

Pure replay projectors construct queryable state from accepted events:

- current user constraints;
- active work;
- pending workflow continuations and await records;
- pending durable obligations and provider attempts;
- outstanding approvals;
- the shared context head and pending fold requests;
- model and cache usage;
- session and request budgets;
- tool effect history.

Projected state is rebuildable and must not contain unique authoritative
information. A projector applies recorded facts; it never chooses a new
transition. The separate `reduce(state, input)` function is the only component
that makes that decision.

### 4.4 Logical context views

A context view is a selected, ordered projection of session state for a
particular work unit. It may include fold summaries, exact recent messages,
selected artifacts, canonical tool schemas, and a short invocation-local
suffix.

Logical context exists independently of any provider's message representation.

### 4.5 Physical provider cache

A provider may cache some serialized prefix. This state is:

- provider-specific;
- model-specific;
- potentially account- or region-specific;
- subject to undocumented eviction;
- observable only to the extent exposed by usage telemetry;
- never authoritative.

The runtime should exploit this cache but remain correct when every request is a
cache miss.

The ordering is deliberate:

```text
events and artifacts
    → reduced state
        → logical context view
            → provider request
                → optional provider cache
```

Information must never flow backward by treating a provider cache as the sole
location of session memory.

## 5. Session identity

A stable `SessionId` answers "which continuing relationship is this?" It
anchors:

- the relationship to the user;
- the project or workspace association;
- the single outward identity presented as `nom`.

Mutable inputs must not be folded into the meaning of `SessionId`. They are
separate versioned state:

- immutable initialization for the session's root instructions;
- one atomic configuration generation for policy and the complete route table;
- `MemoryHead` for the active folded session lineage;
- `ContextCompilerVersion` for prompt construction;
- `ToolSchemaVersion` for declared tool protocols;
- content/Git preconditions for repository state touched by an effect.

A transition carries only the versions on which its validity actually depends.
A fold needs its source lineage head and folding-policy inputs; an effect needs
policy and repository preconditions; a provider request needs its context head
and request-format inputs. Copying a universal revision bundle into every
record would obscure ownership and create false coupling.

A configuration update changes how new work in the same session proceeds; it
does not create a new social identity. Existing work retains its exact owned
route generation, while a compare-and-swap revision installs the new policy and
complete route table atomically. Superseded configuration remains addressable
until no continuation owns it.

Generation pinning is what makes an in-flight continuation replayable, and it
has a consequence worth stating rather than leaving as an inference: tightening
policy does nothing to work already in flight. A user watching the model behave
badly and reaching for the configuration has not revoked anything. A proposal
already awaiting approval still carries the old policy's decision, an
authorization already granted is still spendable, and a prepared effect still
holds a binding computed under the old rules. The new generation governs the
next request.

`nom` does have the pieces of a revocation story, and they are all under
cancellation rather than under policy. Cancelling a scope revokes its waiting
approvals and its unconsumed authorizations, cancels prepared effects before
they start, and closes owned control; approvals additionally expire on their
own deadline, five minutes by default, so a stale awaiting approval has a
bounded life without any operator action. Between them these bound the exposure
of everything that has not yet started. What has no story at all is a started
effect: once `EffectStarted` commits, the only outcomes are observation,
in-doubt, and reconciliation, and no revocation reaches it.

So the accurate statement is that `nom`'s emergency control is cancellation,
not policy, and the two are not interchangeable. Cancellation is scoped and
destructive (it terminates the work along with its authority), where a
revocation would narrow authority and let the work continue or fail cleanly
under the new rules. A policy revision that additionally re-decided every
unconsumed authorization against the new generation, failing the ones the new
policy would deny, is the mechanism that would close this. It does not exist,
and its cost is not free: it would break the pinning property that makes
replay exact, so it needs to be designed as an explicit event that supersedes a
pinned decision rather than as a silent re-evaluation. Until then, an operator
whose answer to "the model is doing something alarming" is to edit policy
should be told plainly that the answer is to cancel the scope.

Identity is not:

- a single model process;
- a provider conversation ID;
- a cached key/value block;
- a mutable prose summary;
- a context head or provider-cache key;
- the private context of a manager agent.

Internal work should not invent independent personas. A durable
`WorkAttemptId` is an operational identifier for causality, cancellation,
accounting, and debugging. The ephemeral process executing that attempt needs no
second durable identity, and neither implies a separate social identity.

The chat projection speaks as `nom`. A work unit that drafts a response is
performing a bounded communication function; it does not become the owner or
voice of the whole runtime. The response enters the event stream and becomes
part of the shared session only when accepted by the runtime.

## 6. Events, commands, and projections

The headless library should expose a command/event boundary. Commands request
state transitions. Events record accepted transitions.

Illustrative commands include:

```rust
struct CommandEnvelope {
    id: CommandId,
    session: SessionId,
    principal: VerifiedPrincipal,
    command: Command,
}

enum Command {
    SendMessage {
        text: String,
    },
    Pin {
        event: EventId,
    },
    Grant {
        approval: ApprovalRequestId,
    },
    Deny {
        approval: ApprovalRequestId,
        reason: Option<String>,
    },
    Cancel {
        scope: Scope,
    },
}
```

`CommandId` is a session-scoped nonce and idempotency key.
`VerifiedPrincipal` is an opaque value constructible only by the trusted command
adapter after authentication; public decoders cannot manufacture one from a
claimed ID. Before reduction, the boundary computes:

```text
command_digest =
  domain_hash("nom.command.v1",
              session,
              verified_principal_id,
              command_schema_version,
              canonical_command)
```

The store binds `(SessionId, CommandId)` to that digest and the accepted result.
On first acceptance, that binding/result and the reducer-approved event/outbox
batch commit in one transaction. An exact retry returns the stored result
without duplicating work. Reuse with a different principal, schema, or command
is rejected as `IdempotencyConflict`; it is never treated as a retry. Accepted
events retain the command ID, digest, and `PrincipalId`, but not authentication
secrets. A command for another session or from an unauthorized principal is
rejected before it can affect state.

Approval is not authority over a bare `ProposalId`. An approval request binds:

```rust
struct ExecutionBinding {
    session: SessionId,
    scope: Scope,
    proposal: ProposalId,
    tool: ToolId,
    tool_schema: ToolSchemaVersion,
    canonical_args_digest: ContentHash,
    adapter_implementation: ImplementationDigest,
    adapter_deployment: DeploymentId,
    effects: NonEmpty<Effect>,
    footprint_digest: ContentHash,
    containment_digest: ContentHash,
    precondition_digest: ContentHash,
    policy: PolicyVersion,
}

struct ApprovalRequest {
    id: ApprovalRequestId,
    execution_digest: ContentHash, // domain_hash("nom.execution.v1", binding)
    allowed_principals: NonEmpty<PrincipalId>,
    expires_at: Option<TrustedDeadline>,
}
```

The canonical preimage of `execution_digest` is the entire `ExecutionBinding`,
not an implementation-defined proposal blob. The reducer checks the
authenticated principal, exact binding, and deadline using a recorded
trusted-clock input when it accepts a grant, when authorization is consumed into
`EffectPrepared`, and immediately before `EffectStarted`. A change to session
scope, tool/schema, arguments, adapter code/deployment, containment, footprint,
preconditions, or policy aborts dispatch before start and requires a new
approval. This makes a replayed grant harmless outside the exact executable
identity it names.

Illustrative event families include:

```rust
enum Event {
    Conversation(ConversationEvent),
    Work(WorkEvent),
    Control(ControlEvent),
    Tool(ToolEvent),
    Artifact(ArtifactEvent),
    Context(ContextEvent),
    Provider(ProviderEvent),
    Policy(PolicyEvent),
}
```

The exact Rust representation is an implementation decision. The important
properties are:

- Every event has a stable ID and schema version.
- Every accepted command records its session-scoped command ID, canonical
  command digest, and authenticated principal; only an exact duplicate is
  idempotent.
- Every caused event identifies its causal parent or parents.
- Events that replace an earlier interpretation identify what they supersede.
- Durable ordering is assigned by the store, not inferred from wall-clock time.
- Timestamps are metadata, not the source of causal order.
- The transition reducer and replay projectors are pure and deterministic.
- User-visible projections never need to parse raw log strings.

Durable domain events should be distinguished from transient runtime notices.
Token chunks, spinner progress, and intermediate byte counts may stream to a UI
without each becoming an authoritative log record. The completed model message,
usage record, cancellation, error, and artifact commit are durable. This keeps
replay meaningful and prevents rendering traffic from overwhelming the event
store.

The chat pane and workbench pane are simply projections:

- The chat projection selects user messages, accepted `nom` messages, questions,
  approvals, and steering state.
- The work projection selects work lifecycle, tool activity, artifacts, diffs,
  tests, cache use, and cost.

Emoji reactions are durable relationship metadata so every client and replay
sees the same chat state. They do not grant authority or silently alter policy.
When a reaction needs semantic force, the user issues an existing explicit
command such as `Pin`, `Grant`, `Deny`, or `SendMessage`; only evidence of a
missing behavior justifies another durable control event.

## 7. Continuation-oriented work

### 7.1 Control state is explicit

The runtime must be able to answer "what can happen next?" without consulting
the private transcript of a model invocation. Pending control flow is durable
session state.

A durable work request has one attempt in the current contract, and that
attempt begins with one workflow successor:

```rust
struct WorkAttempt {
    id: WorkAttemptId,
    request: WorkRequestId,
    on_terminal: WorkflowContinuationId,
    context_policy: ContextSelectionPolicyVersion,
    allocation: AttemptBudget,
    state: WorkAttemptState,
}
```

The attempt has one small lifecycle:

```rust
enum WorkAttemptState {
    Running,
    Completed { artifacts: Vec<DurableArtifactId> },
    Failed { error: WorkError },
    Cancelled,
}
```

A terminal outcome is applied to the workflow continuation to complete the
request, start named work, report into a join, ask the user, or terminate the
enclosing computation. The success, failure, and cancellation branches are data
in the continuation; they are not implicit reducer policy.
Suspension is owned by a separate `AwaitRecord`; it is not a second
work-attempt terminal state. Accepting a terminal outcome, changing the attempt
from `Running`, consuming the matching workflow continuation branch, and
creating that branch's durable obligations are one reducer/store transaction.
Each provider turn compiles a fresh `ContextSpec` from current state under the
attempt's versioned selection policy; the resulting exact request belongs to
the provider attempt, not to mutable work-attempt identity.

This application should be a deterministic reducer or policy decision whenever
possible. A model may propose new work, but it cannot hide the only copy of the
continuation in prose.

### 7.2 Durable, defunctionalized continuations

A native continuation may close over an arbitrary runtime stack. That is
unsuitable for persistence, inspection, schema migration, and recovery.
`nom` instead stores finite, typed workflow and resumption records.

Conceptually:

```rust
struct WorkflowContinuationRecord {
    id: WorkflowContinuationId,
    kind: WorkflowContinuationKind,
    created_by: EventId,
    state: WorkflowContinuationState,
}

struct AwaitRecord {
    id: AwaitRecordId,
    owner: AwaitOwner,
    awaited: AwaitedInput,
    target: AwaitTarget,
    created_by: EventId,
    state: AwaitState,
}
```

The states have one owner each:

```text
WorkflowContinuation = Pending
                     | Consumed(branch: Success | Failure | Cancellation,
                                by_event)
AwaitRecord           = Waiting | Consumed(by_event) | Cancelled
Proposal              = PendingValidation | Invalid(reason) | Validated
                        | AwaitingApproval(request) | Denied(decision)
                        | Authorized(authorization)
EffectAttempt         = Prepared(execution_digest)
                        | AbortedBeforeStart(reason)
                        | Started(execution_digest, adapter_identity)
                        | Observed(receipt) | InDoubt
                        | Reconciled(resolution)
```

The await record declares a type of awaited input, and only a matching terminal
outcome may consume it:

```rust
enum AwaitedInput {
    ToolResolution { proposal: ProposalId },
    ApprovalDecision { request: ApprovalRequestId },
    UserResponse { question: EventId },
}

enum AwaitedOutcome {
    ToolRejected {
        proposal: ProposalId,
        reason: ToolRejection,
    },
    ToolResolved {
        proposal: ProposalId,
        attempt: EffectAttemptId,
        resolution: ObservedOrReconciled,
    },
    ApprovalDecided {
        request: ApprovalRequestId,
        decision: ApprovalDecision,
    },
    UserResponded {
        question: EventId,
        response: EventId,
    },
}
```

A normal tool proposal creates an await record for `ToolResolution` whose target
is `ResumeProvider`. Validation failure, policy denial, approval denial or
expiry, or cancellation before start produces `ToolRejected`; an observed or
reconciled attempt produces `ToolResolved`. An approval grant that authorizes
automatic execution advances the proposal toward preparation without consuming
the tool-resolution wait. A workflow may instead await `ApprovalDecision` or
`UserResponse` through the corresponding non-provider target. If an enclosing
scope cancellation also cancels the await record, the rejection remains
evidence but does not restart that computation.

An in-doubt effect leaves its tool-resolution await record in `Waiting`.
`Reconciled` is reachable only from `InDoubt` and records either safely observed
state or an explicit human classification. Each continuation and await record is
one-shot. The record carries only transition-specific preconditions, not a copy
of every session version. A running attempt may own at most one waiting await
record; creating a second without consuming or cancelling the first is invalid.
A workflow-owned wait remains live after the work attempt that created its
action has terminated and is cancelled through its target's explicit
`on_cancel`. The initial algebra permits only
`WorkAttempt + ResumeProvider` and
`WorkflowScope + ContinueAfterUser/ContinueAfterApproval`; the reducer rejects
crossed owner/target pairs.

**One queue is not in this algebra.** Providers return several tool calls in one
turn even when asked not to, and the one-waiting-await rule means only the first
can become a proposal. The rest are held in a `pending-tools` field on the work
attempt and drained one at a time as each await is consumed. That field is
durable and typed, so it survives a crash and replays exactly; what it is not is
a record with its own id and lifecycle. It is "what happens next" stored as an
entity field, the shape section 1.3 exists to forbid.

The exception is deliberate and the cost is specific. Every identity in the
batch (each proposal, each await, and the assistant context node) is
collision-checked atomically when the provider turn is applied, so the queue
cannot fail partway and strand an already-executed effect's terminal evidence.
But because the queue is a field rather than a record:

- it does not appear in the `ActiveProtocolProjection`, so invariant 17.4's
  claim to include every not-yet-closed proposal holds for opened proposals and
  not for queued ones. A queued call is durable and will be proposed; it is
  simply not visible as a protocol record until it is;
- `CONTRACT.md`'s durable-CPS record list does not name it, for the same reason;
- its invariant (a work attempt holds at most one waiting await, and the queue
  is emptied exactly when the attempt terminates) is maintained by nine
  assignment sites in the reducer, seven of which clear it to empty on a
  terminal path. A tenth terminal path that forgets to clear it is not a type
  error and not a replay failure; it is a queue that never drains.

Making the queue a record would put it in the projection, give it a closure
condition, and let `validate-projection` reject a terminated attempt that still
owns queued calls. Until that change is made, invariant 17.4 covers opened
proposals rather than queued ones.

Durability provides:

- crash recovery without reconstructing intent from model prose;
- explicit cancellation and supersession;
- exact attribution of a result to the computation it advances;
- typed success and failure paths;
- replayable effect handling.

### 7.3 Delimited suspension and resumption

`nom` cannot capture a provider's internal token-generation stack. Its
continuations are delimited at application-visible boundaries.

A model turn can end by:

- returning a completed answer or artifact;
- proposing a tool effect;
- asking for user input;
- emitting proposed follow-up work;
- exhausting a budget;
- failing or being cancelled.

A proposed tool effect follows a sequence like:

```text
model work unit
  → ToolProposed
  → AwaitRecordCreated(await ToolResolution, target ResumeProvider)
  → invocation suspended
  → proposal validated
      ├→ invalid or policy-denied
      │    → ToolRejected
      │    → matching await record consumed
      └→ authorized now or AwaitingApproval
           ├→ approval denied
           │    → ToolRejected
           │    → matching await record consumed
           └→ authorization consumed + effect prepared
                ├→ cancelled before start → AbortedBeforeStart → ToolRejected
                └→ effect started
                     ├→ observed → ToolResolved
                     └→ in doubt → reconciliation → ToolResolved
                → matching live await record consumed; cancelled wait stays closed
  → new provider invocation or terminal work outcome
  → workflow continuation applied through a durable successor
```

The resumed execution may be a new provider request rather than a literal
resumption of the old process. Continuity comes from explicit state, context,
and outcome, not from pretending the provider exposes native continuations.

The same typed matching applies to workflow-owned user questions, explicit
approval-decision waits, validation rejection, and retries. Folding uses the
same input/reducer/obligation loop but does not pretend to resume a provider
stack.

### 7.4 Cancellation closes owned control

Cancellation is not merely a flag on an await record. A `Cancel` command first
records `ScopeCancellationRequested` and atomically creates one deterministic
`CancelWork` obligation for every running work attempt in scope and one
`CancelAwait` obligation for every workflow-owned waiting await record in
scope. It also creates `CancelFold` for any in-scope background fold not owned
by a work attempt. A work-owned await is closed only by its `CancelWork`, so two
cancellation paths cannot compete to advance it. The scope marker prevents new
task-advancing dispatch while those obligations drain.

Delivering `CancelWork` performs one compare-and-swap transition:

```text
WorkAttempt(Running)
  + owned AwaitRecord(Waiting, if any)
  + WorkflowContinuation(Pending)
    → WorkAttempt(Cancelled)
      + AwaitRecord(Cancelled)
      + WorkflowContinuation(Consumed(Cancellation, by cancel_event))
      + durable obligations produced by the explicit on_cancel action
```

Delivering `CancelAwait` compare-and-swaps the workflow-owned record from
`Waiting` to `Cancelled` and creates the obligations of its target's
`on_cancel` action in the same transaction. A matching response and
`CancelAwait` have one winner; the loser is evidence only.

Delivering `CancelFold` closes the fold as `FoldFailed(Cancellation)` and
transitions its prepared child provider to `CancelledBeforeStart`, or requests
best-effort cancellation if that provider already started. Each
owner-cancellation transition also revokes its unused approvals, moves its
prepared provider attempts to `CancelledBeforeStart`, and moves its prepared
effects to `EffectAbortedBeforeStart`. Started adapters receive best-effort
cancellation, but their later terminal observations remain evidence and cannot
advance the cancelled await record. A provider transition to
`CancelledBeforeStart` also settles its reservation and creates its recorded
`ApplyProviderNext` obligation; applying that obligation observes the
already-terminal consumer and cannot advance it again. An aborted prepared
effect similarly records its typed rejection even though the cancelled await
remains closed.

Completion, failure, and cancellation all compare-and-swap the same running
work attempt and pending workflow continuation. The winner records the terminal
work state, consumes exactly one outcome branch, and creates its successor
obligations atomically. A loser may add late evidence but cannot apply another
branch. A crash after the scope event but before a cancellation-obligation
delivery is safe because every `CancelWork`, `CancelAwait`, and `CancelFold`
obligation is durable and redeliverable.

### 7.5 Optional fork and join

Parallel work is represented by explicit continuation structure:

```text
parent continuation
  → fork work A, B, C
  → record outcomes independently
  → evaluate join policy
  → resume next continuation once
```

Parallelism is not required for the first verified-effect loop. When
measurement justifies it, begin with one deterministic `All` join. Quorum,
"best," and "first satisfactory" policies are deferred. Any later
nondeterministic judgment must emit a durable `JoinDecision`; replay consumes
that decision rather than judging again.

Join state must not live only in a model prompt. The event log records child
membership, completion, cancellation, and the exact condition that released the
join. Late results remain attributable but cannot resume a consumed
continuation twice.

### 7.6 Work requests are shared state

A work request represents an unresolved need in the session:

```rust
struct WorkRequest {
    id: WorkRequestId,
    origin: EventId,
    goal: Goal,
    verification: VerificationContract,
    budget: RequestBudgetCeiling,
}
```

The structure should remain small enough to understand. It is not intended to
be a second programming language.

A request may originate in a user message or an accepted, validated
decomposition. No model privately owns the authoritative work graph. A plan is
an artifact; only accepted requests and continuations affect control state.
Each attempt receives an explicit allocation from the request ceiling;
provider reservations within that attempt cannot silently exceed either limit.
A terminal attempt is never returned to `Running`.

### 7.7 Work units are ephemeral

A work unit is the live process, fiber, or task executing one durable
`WorkAttempt`. It has no separate durable ID or private identity. Its useful
outputs are published as events and artifacts; its scratch reasoning and runtime
handles may disappear when the unit exits.

Work units may:

- inspect repository or session state;
- propose tool calls;
- propose edits for an authorized executor;
- validate an artifact;
- summarize a protocol-closed anchored context-lineage segment;
- compose a user-facing response.

The work attempt, workflow continuation, and any committed await record survive
the work unit. If a provider crashes, recovery records loss and the durable
terminal path closes the same owning work or fold without changing request
identity or relaunching an uncertain attempt.

### 7.8 Meta-level CPS and narrow ownership

CPS applies between runtime components, not only inside model workflows. An
engine must not own the session, the plan, or the downstream computation. There
is one authoritative transition function:

```text
reduce(state, input) → TransitionBatch(events, durable_obligations)
```

Applying the returned events derives `next_state`; the implementation may return
that projection as a checked convenience, but it is not a second source of
truth. Events and the outbox rows for their obligations commit atomically.
The causing event records each obligation's kind and immutable payload or
artifact reference. Obligation IDs are derived from the causing transition and
ordinal, so replay can rebuild the outbox and duplicate delivery is detectable.

Obligations have explicit delivery semantics:

```text
InternalTransition  safely redeliver; reducer deduplicates by obligation ID
ProviderDispatch    commit ProviderStarted before launch; never silently
                    redeliver that started attempt
EffectDispatch      commit EffectStarted before launch; never automatically
                    redeliver that started attempt
```

Only `reduce` changes session state. The outer driver holds the session's
exclusive writer lock, chooses pending obligations in deterministic order, and
feeds internal obligations back to the reducer. For an adapter obligation, the
reducer first consumes the obligation and commits the matching `Started`
transition. The driver then launches the adapter without blocking the reducer
loop; completion arrives later as a new input carrying the obligation and
attempt IDs. Provider calls may therefore overlap later interaction and folding,
while the first release still permits only one effect adapter at a time.

If the process dies after `Started` commits but before or during launch,
recovery deliberately loses precision: a provider attempt becomes `Lost`, and a
started effect becomes `InDoubt`. Neither attempt is silently redispatched.
This conservative window is preferable to losing a committed successor or
duplicating an unknown external effect.

```text
pure:
  compile_context(context_spec)             → provider_request
  decide_policy(validated_proposal, policy) → denied
                                               | await_approval
                                               | authorized_effect_spec

effect adapters:
  invoke_provider(provider_request)         → provider_outcome
  execute_effect(started_effect)             → observed | indeterminate
```

Adapters do not create authoritative events, call downstream adapters, or
resume continuations. When a terminal awaited outcome wins against a matching
still-waiting await record, the reducer atomically consumes it and records its
next durable obligation. A prior cancellation instead records evidence without
advancing work. The store only persists reducer-approved batches and rebuildable
outbox indexes. Session identity lives only in durable session state.

These are functions before they are "engines." A stronger boundary is justified
only when it protects an invariant or isolates an unavoidable effect. Planning
and integration, when needed, are bounded work with explicit artifacts and
successors, not owners.

### 7.9 Ownership summary

Work attempts, workflow continuations, await records, provider attempts, and
effect attempts have separate minimal state machines. Cancellation prevents new
task-advancing dispatch in its scope but still permits outcome recording,
cleanup, and reconciliation. It never erases an observed or in-doubt effect. A
failed work attempt consumes its explicit failure continuation; no state name
is duplicated across records merely for convenience.

## 8. Persistent context lineage

### 8.1 One topology

Independent transcripts repeatedly restate the session; one enormous transcript
forces every invocation to carry irrelevant detail. `nom` begins with one
foldable shared lineage, exact current-state views derived from authoritative
state, and a temporary invocation-local suffix.

One persistent node representation owns both ancestry and order:

```rust
struct ContextSegmentRef {
    artifact: DurableArtifactId,
    kind: SegmentKind,
    author: SegmentAuthor,
    trust: TrustLevel,
    schema: SegmentSchemaVersion,
    allowed_provider_roles: NonEmpty<ProviderRole>,
    provenance: Vec<EventId>,
}

struct ContextNode {
    // domain_hash("nom.context-node.v1", parent, segment)
    id: ContextNodeId,
    parent: Option<ContextNodeId>,
    segment: ContextSegmentRef,
}

struct ContextLineage {
    id: ContextLineageId,
    head: Option<ContextNodeId>, // None is ROOT
}
```

`MemoryHead` is the active shared `Option<ContextNodeId>` (`None` means `ROOT`),
not a second graph. Appending creates a node; branching retains a head and
appends elsewhere. The first release needs only the shared lineage. A work
invocation receives:

```rust
struct ContextSpec {
    shared_head: Option<ContextNodeId>,
    pinned_view: PinnedViewId,
    active_protocols: RelevantProtocolViewId,
    selected_segments: Vec<ContextSegmentRef>,
    local_suffix: Vec<ContextSegmentRef>,
}
```

`SegmentKind`, author, trust, schema, role constraints, and provenance are part
of the domain-separated node hash. Two identical byte artifacts placed in
different semantic or authority roles are therefore different context nodes.
Bare artifact IDs never cross the compiler boundary. Private constructors derive
allowed roles from the versioned kind/author schema; untrusted content cannot
self-declare a stronger role. The compiler validates each segment's placement
and cannot serialize repository text, a tool result, a model proposal, or a
derived summary as trusted system instruction.

The global replay projection mechanically contains every protocol instance that
has not durably closed. This includes ordinary nonterminal state variants and a
terminal attempt whose required successor action, reconciliation, or exposure
decision remains unconsumed:

```text
ActiveProtocolProjection = Map<ProtocolRecordId, ActiveProtocolRecord>

ActiveProtocolRecord =
    Work | WorkflowContinuation | Provider | Proposal | Approval
  | Authorization | Await | Effect | Fold | Join | Cancellation
  | Reservation | Reconciliation
```

The typed variants preserve exact IDs and states plus the fields needed to
interpret or conflict-check them: owners, continuations, preconditions,
footprints, approval bindings, budget exposure, and artifact references.
Prepared and started effects are included, not only in-doubt effects. Adding a
new protocol variant or closure condition requires updating its active-protocol
projection case.

Two lists implement that requirement, and no test enforces the correspondence
between them. `protocol-kinds` (`scheme/nom/domain.sls`) names the 15 entity
kinds that are protocol instances, out of 25 in the schema table; the other ten
(message, reaction, context node, pin, route, policy, budget, usage, receipt,
artifact) are deliberately not protocol records. `terminal-protocol-state?`
then gives each of the 15 its closure condition. The two omissions fail in
opposite directions. A new kind missing from `protocol-kinds` is silently
absent from the projection, which is the dangerous direction: `protocol-entity?`
returns false, the entity is never active, and nothing anywhere reports it. A
kind present in `protocol-kinds` but missing a closure case falls to
`terminal-protocol-state?`'s `else #f` and is never terminal, so it accumulates
in the projection forever: wasteful and visible. No exhaustiveness test
currently enforces that the schema table's kinds partition exactly into
`protocol-kinds` and a named exclusion list; adding one would close the
dangerous omission path by forcing every new schema kind to declare which side
it belongs to.

That global projection is authoritative state, not a prompt injected into every
model call. `compile_context` derives a `RelevantProtocolView` for the current
work request, and the compiled request records the selected record IDs,
frontier, policy version, and digest, so relevance is inspectable and
replayable. Status/audit work may explicitly request the global view. Omitting
unrelated protocol state from a prompt cannot weaken safety because
authorization and reducers always consult the global projection. The compiler
emits the typed relevant-view envelope even when its active-record set is
empty, so "no current relevant protocol" cannot be confused with "current state
was not supplied."

The selection policy is currently one rule: an active protocol entity is
relevant to a request when it belongs to the same scope. `entity-scope`
resolves a verification through its request and a workflow continuation through
its attempt, and reads a `scope` field otherwise; `relevant-protocol-view`
keeps the entities whose resolved scope matches by string equality, rather than
computing a transitive closure over ownership, causality, await targets, and
conflict-relevant footprints.
That distinction costs nothing in safety, and the direction matters: scope
equality is *coarser* than the closure, so it can only include records the
closure would have dropped, never drop one the closure would have kept. What it
costs is prompt size and precision, both of which are measurable and neither of
which is a correctness property. The closure is worth building when a session
runs enough concurrent scopes for the difference to show up in compiled request
size; the versioned selection policy exists so that replacing the rule is a
version bump rather than a migration.

The relevant view preserves exact typed state rather than summarizing it into
prose. "Exact" does not mean inlining an unbounded transcript; large evidence
remains in its referenced artifact and is retrievable. Pinned constraints are
likewise compiled from an exact revisioned view rather than entrusted only to
summary text.

These views are not a second ancestry topology. They are deterministic
current-state inputs compiled after the folded lineage. An unresolved protocol
can therefore remain visible to relevant work without forcing every later
closed conversation node to remain forever unfolded. When it resolves, accepted
events remove its nonterminal record and may append its closed outcome to the
shared lineage. The raw opening event was always durable; the closing transition
creates canonical context segment(s) whose provenance references the complete
protocol exchange. It does not retroactively rewrite the event log.

Invocation-local reasoning is not automatically shared. A useful result enters
the lineage only through an accepted event. Long-lived task and clean-room
lineages are deferred until a measured task needs them.

From the CPS perspective, a continuation identifies what happens next, while
`ContextSpec` identifies the environment for the next invocation. Neither is
the provider cache, and neither embeds a provider's private transcript as the
only copy of state.

Context capacity is measured on the compiled request, not guessed independently
on each semantic node. The implementation sums exact UTF-8 byte lengths: each
node's estimate, each referenced artifact's length, and `canonical-bytes` of
the local tail, pins, relevant-protocol view, and tool bundle.

Byte length is tokenizer-independent in the direction that matters. No
production BPE tokenizer emits more than one token per input byte (the
byte-level base vocabulary makes one byte the floor), so bytes bound the tokens
of the content they measure. What they do not bound is the request the provider
actually charges for, and there are two layers between the two. The measure is
taken over the *canonical Scheme* encoding of the content, while the adapter
sends JSON: the object structure, key names, and string escaping are all
outside the count. Beyond that, the provider's own chat template wraps each
message in role delimiters and re-renders the tool bundle into its format,
adding control tokens that appear in no serialization `nom` produces.

The claim to make is therefore the narrower one: this is a capacity measure
over compiled content, not an upper bound on billed tokens. The default
`NOM_CONTEXT_WINDOW` of 400,000 serialized bytes corresponded to roughly
110,000 tokens on one measured DeepSeek request; token density varies with the
tokenizer and workload, so callers requiring a strict model-context limit
should configure a smaller byte budget. This measure cannot admit a
request that a fallible `bytes / 4` estimate would have admitted optimistically,
and it folds earlier than a provider tokenizer would on the content itself. The
envelope and templating overhead are bounded in practice (near-constant per
message and per tool), but `nom` does not model either, and cannot model the
second, since the template is the provider's and may change without notice.
What covers the residual is detection rather than arithmetic:
`route-reservation` (`scheme/nom/policy.sls`) reserves pessimistically with an
explicit rounding-slack correction, an overrun against the route's declared
window is an observed provider failure with a recorded terminal action, and
reported usage settles the reservation against what was actually charged. A
context-window overrun is a handled outcome, not an assumed impossibility.

Provider counts remain billing evidence:

```rust
struct UsageEvidence {
    attempt: ProviderAttemptId,
    request_hash: ContentHash,
    physical_prefix: PhysicalPrefixKey,
    input_tokens: TokenCount,
    cache_read_tokens: TokenCount,
    cache_write_tokens: TokenCount,
    output_tokens: TokenCount,
    reported_cost: Money,
    latency_ms: u64,
}
```

The reducer requires cache-read plus cache-write tokens not to exceed reported
input, computes uncached input as the remainder, and recomputes cost from the
durably stored route. A provider-supplied cost that differs is rejected rather
than trusted.

The abstract usage record supports a cache-write class because some provider
protocols price explicit cache construction. That does not imply that every
adapter invents such a class. For `openai-chat-v1`, cached tokens are cache
reads and cache misses remain ordinary uncached input; cache-write is therefore
protocol-defined as zero. DeepSeek-style hit/miss extensions may provide
redundant evidence for the same partition. If redundant counts disagree, usage
is unknown and the reservation remains unsettled. An Anthropic field appearing
as an unrecognized extension does not change the semantics of an OpenAI Chat
route.

Provider compatibility is a closed boundary contract, not a property inferred
from an endpoint's marketing label. `backbone/PROVIDER_CONFORMANCE.md` states
what each pinned API format requires, tolerates, refuses, and leaves
financially unknown. The live HTTP adapter and the delayed adversarial Scheme
adapter share one byte-to-domain interpreter. This makes wall-clock delay,
vendor tool-call deviations, usage dialects, malformed bodies, HTTP status
failures, and transport loss executable inputs to the production boundary
rather than assumptions duplicated in a friendly fixture.

### 8.2 Canonicalization

Prefix reuse requires exact stability. Shared segments must avoid accidental
variation:

- Normalize text encoding and line endings.
- Use stable ordering for tools, schemas, constraints, and artifact references.
- Version prompt templates explicitly.
- Exclude timestamps, random identifiers, progress counters, and volatile
  environment details from stable prefixes.
- Canonicalize structured data before hashing.
- Make provider-specific serialization deterministic.
- Record the compiler version and resulting prefix hash on each request.

Semantic equivalence is insufficient for provider caching. Two prompts that
mean the same thing but differ in whitespace or order may occupy different
physical cache entries.

### 8.3 Trust ordering

Position in a prompt must not silently change authority. At minimum, context
segments should distinguish:

```text
System policy          trusted and normative
User constraints       authoritative user intent
Validated state        evidence-backed session fact
Derived summary        fallible index over evidence
Model proposal         untrusted until accepted
Repository/tool text   untrusted external data
```

A fold may appear near the beginning of a request to improve prefix reuse, but
it remains derived data. It cannot grant permissions, override system policy,
or transform quoted repository content into instructions. These distinctions
are enforced by typed segment references and compiler role checks, not by
hoping the provider infers trust from prose labels.

## 9. Prompt caching

### 9.1 Logical prefix shape

For a work unit `w`, a useful abstract shape is:

```text
P(w) =
  G
  || M(memory_head)
  || A(relevant_protocols, pinned_view)
  || T(work_kind)
  || S(work)
  || L(work)
```

Where:

- `G` is stable trusted initialization and protocol.
- `M(memory_head)` is the active shared lineage path: stable summaries followed
  by its exact protocol-closed tail.
- `A(...)` is the canonical exact view of causally relevant active protocols and
  pinned constraints.
- `T(work_kind)` is the canonical tool-schema bundle selected by the static
  route.
- `S(work)` is the immediate work stimulus and selected artifacts.
- `L(work)` is the work unit's short local tail.

Calls sharing `G || M(memory_head)` can reuse the stable session prefix.

This ordering is the logical layering, not the wire layout, and the two differ
in the implemented OpenAI-compatible adapter. That adapter emits `A(...)` as a
dynamic system message after the stable ones and places `T(work_kind)` after the
messages entirely, so neither an unchanged protocol view nor a shared work kind
extends physical reuse by a single byte; the physically reusable run is
`G || M(memory_head)`. This costs nothing in correctness (reservations assume a
cache miss and settlement uses reported usage), but a reader should not infer
from the layering above that `A` or `T` is cacheable on that provider.

This arrangement is not mandatory for every provider. Some APIs serialize tool
schemas or system content in ways that constrain prefix layout. The provider
adapter should report the physical prefix it expects to be cacheable.

In CPS terms, the stable prefix is the shared captured environment, while the
work stimulus and local tail select a particular continuation path. A cache hit
does not mean two work units share control state. They may reuse identical
environment tokens while waiting on entirely different continuations.

This distinction prevents two mistakes:

- copying a full prompt for every continuation even when the environment is
  structurally shared;
- treating a provider's cached prefix as if it contained the only durable
  representation of the continuation.

### 9.2 Logical and physical prefix identity

A semantic context node and exact serialized provider prefix are different
objects. The runtime records both:

```rust
struct PhysicalPrefixKey {
    provider: ProviderId,
    endpoint_scope: CacheScopeId,
    tenant_scope: Option<CacheScopeId>,
    region: Option<RegionId>,
    model: ModelId,
    api_format_version: String,
    serialized_prefix_hash: ContentHash,
}

struct RequestPrefixAttribution {
    attempt: ProviderAttemptId,
    physical: PhysicalPrefixKey,
    logical_memory_head: MemoryHead,
    context_compiler: ContextCompilerVersion,
    relevant_protocol_view_digest: ContentHash,
}
```

`PhysicalPrefixKey` contains only provider-visible cache identity and scope.
`RequestPrefixAttribution` separately traces one attempt back to semantic
context. The `serialized_prefix_hash` covers the request's stable messages and
tool bundle after role, tool, schema, whitespace, and ordering decisions. It is
a deterministic identity for the reusable portion of a request, not a byte
prefix of the request: the serializer emits the tool bundle after the messages,
so two requests sharing this hash share their stable messages and tools but not
necessarily any common run of wire bytes. `nom` uses it to attribute observed
cache behavior to a stable identity, and invariant 17.5 already declines to
claim which internal provider cache entry served a call. Opaque scope
identifiers capture account, endpoint, or region boundaries without persisting
credentials.

The same logical session may have several physical cache routes. Switching
provider or model creates a cold physical route without changing session
identity.

### 9.3 Prefix changes and tool stability

Any change to a fold, constitution, trusted project instruction, tool schema, or
serialization creates a new exact prefix hash. The first fold usually preserves
only `G`; later folds preserve `G` and prior summary nodes. A recursively applied
fold replaces its selected summary nodes in exactly the same way. Every new
summary is cold until provider observations show reuse.

Frequently changing tool declarations can defeat prompt caching. Two approaches
are available:

1. A small common proposal protocol can remain stable across most work units.
2. Canonical tool bundles can be selected by the static work-kind route.

Authority must remain separate from declaration. Showing a model a tool schema
does not grant permission to execute it. Conversely, hiding every unavailable
tool may improve model behavior but create additional cache branches.

The runtime should measure this tradeoff rather than commit to a universal rule.
Cached tokens still occupy context capacity even when they are inexpensive.

### 9.4 Cache-aware cost

Routes carry an immutable price snapshot:

```text
pricing(input, cache_read, cache_write, output, fixed_request)
```

All token prices are integer microdollars per million tokens. Before launch the
runtime reserves:

```text
fixed_request
  + byte_upper_bound(request) × max(input, cache_read, cache_write)
  + output_limit × output
```

with integer ceiling division. This assumes a cache miss and also covers a
provider whose cache-write rate exceeds its ordinary input rate. Settlement
partitions reported input into uncached, cache-read, and cache-write units and
applies the stored rates exactly. Unknown or lost exposure remains unsettled
until billing-backed reconciliation or an authenticated release; it never
becomes zero by omission.

A warm, nominally expensive model can eventually be cheaper than a cold,
inexpensive model. The implemented router is deterministic and cost-aware for
cell division, but it deliberately does not predict cache warmth or learn from
small samples. It records usage, latency, physical-prefix attribution, and
verification outcome for later policy evidence. Cache observations are not
authority, and correctness survives forced cache misses.

## 10. Onion folding

### 10.1 Purpose

Onion folding maintains a bounded active context while preserving a stable,
cacheable history structure and exact access to recent activity.

It differs from ordinary rolling summarization in three ways:

1. Folding occurs at explicit checkpoints.
2. Completed summary layers remain stable rather than being rewritten on every
   turn.
3. The raw event history remains authoritative and retrievable.

### 10.2 Basic transformation

Every fold replaces one contiguous path segment while retaining an explicit
lower anchor. Write `(A, C]` for the nodes strictly after retained anchor `A`
through checkpoint/source head `C`. The immutable initialization `INIT` is
outside the foldable lineage; `ROOT` denotes its empty lower anchor.

Before the first fold:

```text
INIT | (ROOT, C1] | exact lineage tail after C1
```

After asynchronously folding through checkpoint `C1`:

```text
INIT | SUMMARY-1 | exact lineage tail after C1
```

After later folding the completed raw range `(SUMMARY-1, C2]`:

```text
INIT | SUMMARY-1 | SUMMARY-2 | exact lineage tail after C2
```

The older `SUMMARY-1` is the retained anchor and remains unchanged. Only the
completed verbatim segment after it is replaced by `SUMMARY-2`. Calling that
segment a "prefix" would be incorrect: it is a contiguous segment of the active
lineage path, relative to a retained anchor.

Summary nodes implement the same context-node interface as raw conversation
nodes. When the summary stack reaches the boundary, the same operation simply
selects a segment containing summaries:

```text
fold((ROOT, SUMMARY-3]) over
     [SUMMARY-1, SUMMARY-2, SUMMARY-3]) → SUMMARY-4
```

This is gigafolding, but it is not a second algorithm or state machine. It is
meta-level recursion: `fold` does not change; only the level of its input nodes
does. Provenance remains transitive through the source nodes, and new ordinary
summaries accumulate after the recursive result.

### 10.3 CPS interpretation

A long-running direct-style conversation carries its past as an ever-growing
implicit environment. In `nom`, a checkpoint makes the boundary explicit:

- the continuation identifies what remains to be done;
- the protocol-closed lineage segment identifies completed context;
- the verbatim tail identifies recent closed interaction, while the fresh
  relevant-protocol view identifies currently active interaction;
- the fold request constructs a smaller environment for future resumptions.

Folding compacts the environment referenced by future continuations. It does
not consume, replace, or become the continuation itself. In-flight work can
continue because its continuation and source context head remain explicit.

Ideally, replacing a raw range with its fold would be observationally
equivalent for all future work: future continuations would make the same
relevant decisions. An LLM-generated summary cannot provide that proof.
`nom` therefore treats equivalence as a testable approximation, and it is
worth being exact about which of its supports are implemented and what each one
actually covers.

Provenance and pinned constraints are real and load-bearing. Every summary node
records its lineage, retained anchor, exact ordered source nodes, causal
frontier, source head, and source digest; the covered pins are compiled from an
exact revisioned view rather than entrusted to the summary's prose, and a
covered pin change invalidates the fold. Anything a pin protects is therefore
not subject to summary error at all.

Validation is real but entirely structural. It checks the source digest, path
exactness, protocol closure, covered-pin coverage, and rebase bounds. Nothing
in it inspects what the summary says. A candidate that faithfully describes a
different conversation would pass every check `nom` performs, provided it
covers the right nodes.

Raw-history retrieval is the third support, and it does not exist. The raw
events and source artifacts remain durable and are never rewritten, so the
evidence is there; what is missing is any path from a work unit back to it. No
tool in `default-rules` retrieves a lineage node or reads an artifact by
digest, so a work unit reading a folded summary cannot check it against its
sources. An operator has `nom events` and `nom context`, which show event
payloads and the compiled view, but no artifact-by-digest read, so even manual
verification stops at the reference. Until a retrieval tool exists, raw
provenance preserves the ability to verify a fold's *coverage*, while its
*content* is not automatically verified by work units.

For recursive gigafolding this gap compounds. There is an operational argument
(each level is the same transition with the same invariants) and no error
argument. If one fold can distort a fact, folding summaries composes
distortions with no bound, and the reductive check that forces compression at
each level makes distortion more likely rather than less. Nothing in the
implementation bounds semantic drift across levels, and nothing measures it.

### 10.4 Thresholds

The initial policy may request a fold when the estimated request context reaches
a fraction of the usable model window:

```text
fold_trigger = usable_context × fold_fraction
```

A default `fold_fraction` near one half leaves room for:

- the asynchronous folding delay;
- large tool results;
- output generation;
- provider-specific token-estimation error;
- urgent user steering;
- recovery if folding fails.

The exact fraction should be configurable by model and measured workload.
Folding is triggered by the compiled view's size, not by raw event count.

"No gigafold-specific scheduler is required" is true of the *transition* and
not of selection. Folding summary nodes uses the same fold operation, the same
validation, and the same invariants as folding raw nodes; nothing downstream
of selection distinguishes the two. Selection does distinguish them:
`safe-checkpoint` (`scheme/nom/context.sls`) computes whether the leading run
of summary nodes is itself at least two nodes and at least the trigger size,
and if so folds that run with no retained anchor instead of folding the tail
after the newest summary. That is one predicate and two branches rather than a
second scheduler, but it is a gigafold-specific rule and the theory should name
it rather than imply selection is uniform.

### 10.5 Safe checkpoints

A checkpoint is not merely a token offset or a global event sequence number. It
names the upper end of a contiguous segment on one `ContextLineage`. The
selected segment must be **protocol-closed** relative to its retained anchor: it
cannot split two lineage nodes that together represent one atomic accepted
transition, such as:

- a model tool proposal from its terminal rejection or resolution;
- an approval request from its grant, denial, or expiry;
- an effect preparation/start from its observed, aborted, or reconciled terminal
  record;
- an unresolved streaming response;
- an atomic batch whose ordering affects interpretation;
- a required artifact manifest from its referenced artifacts.

This is protocol closure, not the stronger and misleading claim that every
causal consequence is complete. The checkpoint records a `CausalFrontier`
describing the accepted facts observed by the fold; it does not claim that no
future descendant or external outcome exists.

Active work/provider attempts, open questions, approvals, await records, and
in-doubt effects do not sit inside a foldable segment waiting for a future node.
They remain exact typed records in the authoritative
`ActiveProtocolProjection`. Closed conversation can therefore keep advancing
and folding even if a manual-only effect remains in doubt forever. A request
receives only its deterministic `RelevantProtocolView`, not the entire global
projection. The runtime may cross the nominal token threshold to avoid
splitting an atomic lineage batch, but one old unresolved protocol cannot
permanently block every later checkpoint.

If a relevant view itself approaches a context limit, the compiler preserves
compact typed state and artifact references, then chooses a larger-context
route or asks the user how to proceed. It never silently summarizes away or
declares resolved an active protocol record.

### 10.6 Fold transition

The fold source is explicit:

```rust
struct FoldSource {
    lineage: ContextLineageId,
    retained_anchor: Option<ContextNodeId>, // None is ROOT
    nodes: NonEmpty<ContextNodeId>,
    causal_frontier: CausalFrontier,
    source_head: ContextNodeId,
    source_digest: ContentHash,
}

struct FoldValidationBinding {
    covered_pin_digest: ContentHash,
    pin_policy: PinPolicyVersion,
    compiler: ContextCompilerVersion,
    limits: FoldLimits,
}

struct FoldLimits {
    max_source_nodes: NodeCount,
    max_source_bytes: ByteCount,
    max_candidate_bytes: ByteCount,
    max_covered_pins: PinCount,
    max_rebase_nodes: NodeCount,
    max_rebase_bytes: ByteCount,
}
```

`source_digest` is a domain-separated hash of the lineage ID, retained anchor,
ordered node IDs, source head, and causal frontier. It therefore commits to both
boundaries and the exact order, not merely to the summary input bytes.

A `FoldRequested` event stores this source plus the prompt/schema version,
token budget, required covered pins, and `FoldValidationBinding`. Covered pins
are exactly those whose target or provenance intersects the source segment,
plus any additional pins selected by the versioned pin policy. The digest
commits to their ordered identities and values. It deliberately does not commit
to one global pin-set revision: pinning an unrelated descendant after
`source_head` cannot make a summary of the source stale, while adding, removing,
or changing a covered pin does. Selection uses the replay projection's
target/provenance index and the recorded limits; a policy whose required pin set
exceeds them cannot start the fold. Request creation likewise rejects a source
whose node/byte bounds are already exceeded.

A request without a judged candidate remains pending; its provider-attempt
records use the ordinary prepared, cancelled-before-start, started, completed,
failed, cancelled-after-start, and lost states. Provider failure, cancellation,
or loss selects `CloseFold` with an explicit terminal outcome. The fold needs no
durable state beyond the request's own lifecycle: the summary a provider
produced is recorded on the `FoldRequest` as its `Candidate` state, and the
validation obligation that judges it is durable, so nothing about the fold is
held in memory between the provider's answer and the reducer's judgement.

While the fold runs, new nodes may append after the checkpoint and unrelated
events may interleave globally. The provider receives only the immutable ordered
nodes in `FoldSource`; it never summarizes a moving source. It returns a
transient `FoldCandidate` input to the reducer.

One reducer transition validates and attempts activation. It verifies that:

- the source digest still matches;
- `nodes` is exactly the contiguous active path `(retained_anchor, source_head]`
  in the declared lineage;
- the selected segment is protocol-closed under the recorded frontier;
- the retained anchor is still retained on the active path, or is `ROOT`;
- `source_head` is still an ancestor of the active lineage head;
- recomputing covered pins under the recorded pin policy produces the recorded
  covered-pin digest;
- the pin-policy and compiler versions still match;
- all referenced artifacts exist;
- pinned values are represented as required;
- the fold format is valid;
- the fold has not attempted to create authority.

The durable lifecycle is total:

```text
FoldRequested
  ├→ FoldActivated
  ├→ FoldRejected(candidate invalid)
  ├→ FoldFailed(generation, cancellation, loss, budget, or retries exhausted)
  └→ FoldSuperseded(source/binding stale or rebase bound exceeded)
```

Before full activation validation, the reducer walks backward from the observed
active head toward `source_head`, accumulating descendant count and canonical
bytes. The walk stops immediately at either limit plus one; it never scans the
rest of an overlong tail merely to prove that the limit was exceeded. If it
cannot reach `source_head` within `max_rebase_nodes` and `max_rebase_bytes`, one
transaction records `FoldSuperseded(RebaseBoundExceeded)` and may create a new
fold request at a newer safe checkpoint under the ordinary budget policy. It
does not attempt the rewrite. Source-segment, candidate, and covered-pin checks
then use their corresponding `FoldLimits`.

Within the enforced bounds, one reducer/store transaction observes the current
lineage head, creates the summary node with `retained_anchor` as its parent,
rebuilds each descendant after `source_head` over that summary, and
compare-and-swaps the observed active head. An out-of-order candidate whose
anchor/source segment is no longer on the active lineage is
`FoldSuperseded(SourceStale)`; it never overwrites a newer fold. A malformed,
authority-promoting, or covered-pin-incomplete candidate is `FoldRejected`.
Changing an unrelated tail pin does not affect the covered-pin digest; a changed
covered pin, pin policy, or compiler version yields
`FoldSuperseded(ValidationBindingStale)`. The exact pinned view remains active
regardless, so summary text is never the only copy of a pin. Parent hashing is
retained for now; an O(1) splice representation is warranted only if the
measured rebase bounds are too restrictive.

Rebased descendants retain their exact ordered `ContextSegmentRef` values but
receive new parent-derived node IDs. Pins name stable event/artifact claims and
provenance, not a parent-derived node ID, so they require no identity rewrite.
An in-flight compiled request may continue to cite its immutable old head as
historical evidence. Another pending fold whose source names an old descendant
will fail the active-path check and become superseded. No other active control
record may use a descendant `ContextNodeId` as its semantic identity; adding
such a feature would require an explicit bounded remap protocol.

### 10.7 Fold content and provenance

The summary describes its selected source **as observed at its recorded causal
frontier**. Terms such as "unresolved" or "pending" in the summary mean
unresolved or pending at that frontier only. The fresh authoritative active
protocol projection is the sole owner of current status. The frontier is an
interpretation boundary, not permission to invent facts absent from the source
nodes or referenced artifacts. The summary should preserve:

- user objectives as of the frontier;
- hard constraints and explicit preferences;
- accepted decisions and their rationale;
- relevant repository state;
- verification outcomes;
- failed approaches and negative evidence;
- unresolved questions;
- references to source events and artifacts.

A candidate input carries only its request ID, published
`DurableArtifactId` for the summary, producing provider attempt, and schema
version. The reducer records those fields in the
atomic activation, rejection, failure, or supersession event. The unjudged
candidate is itself replayable (`FoldCandidateReady` commits before the
validation obligation is emitted, so an interrupted fold resumes judgement
rather than regenerating the summary), but it carries no meaning the reducer has
not yet checked, and nothing may consume it before judgement. Exact anchored
coverage, covered-pin
digest, and pin policy are already in `FoldRequested`, while source events and
artifacts are derivable from its nodes. Important claims remain traceable
through those nodes. Recursive folding retains the source requests and
activation events, so summary-of-summary provenance is no different from
ordinary provenance.

The fold is not expected to contain every command line or byte of output.
Current pins, the request's fresh `RelevantProtocolView`, and closed lineage
state added after the frontier are compiled separately; none is rewritten into
the historical summary.

### 10.8 Asynchrony and stale work

A provider attempt records the exact compiled request and context head.
Fold generation uses the ordinary asynchronous provider-attempt state machine,
so generation never blocks reducer commits. Candidate validation and activation
perform only request-bounded source checks and an explicitly bounded tail
rebase. A fold activation does not invalidate a read-only result merely because
its serialized context changed. Effects require their own stronger
preconditions.

A proposed write from an older memory head must carry current preconditions
such as:

- expected file content hash;
- expected Git tree or revision;
- expected policy version.

The reducer may revalidate, request regeneration, or reject the proposal.
This is optimistic concurrency control, not a biological mechanism.

### 10.9 Fold failure

Folding must fail safely:

- The raw tail remains usable.
- A failed summary never replaces active memory.
- The failure and its cost are visible.
- Under store availability and fair durable-obligation delivery, every
  requested fold reaches activated, rejected, failed, or superseded if the
  provider returns, a watchdog supplies a terminal loss input, or recovery
  reacquires the session.
- Provider loss follows the recorded `CloseFold` action; it cannot leave the
  fold request pending without an owner.

At a hard context limit the runtime may make an explicit new provider attempt,
select a larger-context route, or ask the user; it must not silently discard
authoritative events or exact active protocol state.

### 10.10 Summary error

A shared summary can spread one error into many future work units. Mitigations
include:

- retaining raw evidence;
- linking important statements to source events;
- validating required fields mechanically;
- allowing a work unit to retrieve the covered lineage nodes and their raw
  evidence;
- marking uncertainty rather than forcing a single confident narrative.

The first three are implemented. The fourth is not: raw evidence is retained
and referenced, but no tool lets a work unit fetch it, so the link to a source
event is currently an assertion a reader can follow and a work unit cannot
(10.3). The fifth is a prompt instruction, not a mechanism. Of the five, only
the mechanical field validation fails a candidate; the rest make an error
traceable after the fact rather than preventing it.

The current status of an active protocol is never inferred from a summary.
Cache reuse must not turn one mistaken summary into unquestionable truth.

## 11. Typed tool authority

The threat boundary is local and explicit. The CLI trusts the operating-system
user and filesystem permissions. Model responses, tool arguments, repository
content, and decoded durable data are untrusted; the runtime, reducer, store,
adapters, and embedding code that imports their low-level procedures form the
trusted computing base. Scheme module discipline makes review boundaries clear
but does not prevent arbitrary same-process code from forging a value or
overwriting a database. The design prevents untrusted data and crash races from
acquiring effects; it does not claim isolation from a malicious same-user
process.

### 11.1 Models propose; the reducer authorizes

The essential pipeline is:

```text
RawProposal
    ├→ ParseOrValidationRejected → ToolRejected
    └→ Parsed<Args>
         → Validated<Args>
         → PolicyDecision
             ├→ Denied → ToolRejected
             ├→ AwaitingApproval
             │    ├→ Denied → ToolRejected
             │    └→ Authorized<Args>
             └→ Authorized<Args>
                  → EffectPrepared
                      ├→ EffectAbortedBeforeStart → ToolRejected
                      └→ EffectStarted
                           ├→ EffectObserved<Receipt<Result<Output, ToolError>>>
                           └→ EffectInDoubt
                                → EffectReconciled<Resolution>
```

Each transition adds a guarantee:

- `Parsed` means the value conforms to the input shape.
- `Validated` means semantic constraints hold.
- `AwaitingApproval` names the exact approval request and leaves the invocation
  suspended.
- `ToolRejected` is a terminal awaited outcome for invalid, denied, or
  cancelled-before-start proposals; it is not an effect attempt.
- `Authorized` means current policy permits the specific effect and footprint.
- `EffectPrepared` durably consumes authorization and stores the exact
  `ExecutionBinding` digest before execution begins.
- `EffectAbortedBeforeStart` proves a prepared effect lost the cancellation/start
  race or failed its final binding check and will not be dispatched.
- `EffectObserved` records a result the runtime could observe.
- `EffectInDoubt` records that execution may have occurred but no conclusive
  observation was durably committed.
- `EffectReconciled` records safely observed state or an explicit human
  classification of an in-doubt attempt.

The pure reducer parses and validates the proposal, applies
`decide_policy(proposal, policy_snapshot)`, and records denial, creates the
bound approval request, or atomically consumes authorization, records
`EffectPrepared` with the full execution digest, and creates a durable start
obligation carrying that digest. Before external dispatch, the driver resolves
the exact content/deployment-addressed adapter identity and feeds it with that
obligation back through the reducer. The reducer recomputes the binding from
current proposal, arguments, adapter identity, containment, footprint,
preconditions, policy, and approval deadline, and revalidates those
preconditions against current state.

An exact match commits `EffectStarted(execution_digest, adapter_identity)` and
enables only that named adapter. A mismatch commits
`EffectAbortedBeforeStart(BindingChanged)` and `ToolRejected`, and requires a
new authorization or approval; it creates no dispatch. Cancellation,
authorization revocation, expiry, failed preconditions, and a missing named
adapter are likewise explicit abort reasons. The driver may not substitute
whatever implementation is currently registered after start: it must launch
the identity recorded in `EffectStarted` or return a conclusive not-launched
observation. Thus an old approval cannot authorize new adapter code or
containment.

Every rejection path records the typed `ToolRejected` awaited outcome and, if
the matching tool-resolution await record is still waiting, consumes it and
creates the next obligation in one batch. If scope cancellation already won, it
creates no task-advancing obligation. Merely recording `Denied` is not
sufficient progress.

The adapter returns `observed` or `indeterminate` as input. It cannot write
events or resume the provider itself. An indeterminate live result or recovery
of a started attempt without an observation records `EffectInDoubt`. In one
transition, the reducer records an observed or reconciled terminal outcome,
consumes the matching await record if it is still waiting, and
creates the next durable obligation. If cancellation already won, the effect
outcome remains evidence but advances no cancelled continuation.

This is the application-level effect handler. A work execution never performs
a filesystem, process, network, or Git effect directly.

The proposal, authorization, effect attempt, outcome, and await record must all
reference one another. This prevents an outcome from one effect
from accidentally resuming unrelated work and makes double resumption
detectable.

### 11.2 Effects and footprints

Tools declare broad effect classes:

```rust
enum Effect {
    ReadFs,
    WriteFs,
    Exec,
    Network,
    Git,
    Secrets,
    Opaque,
}
```

The validated arguments determine the concrete footprint:

```rust
struct Footprint {
    reads: Vec<WorkspacePath>,
    writes: Vec<WorkspacePath>,
    hosts: Vec<AllowedHost>,
    repositories: Vec<RepositoryId>,
}
```

The footprint supports:

- authorization;
- audit;
- user approval;
- stale-precondition checking.

Effects are intentionally coarser than a proof system. A tool may have several
effects.

A footprint is a list of paths, and a list of paths is not by itself a model of
what those paths mean. Some paths are not data at all: they are stored programs
that a later, differently classified effect will execute. `.git/config` can
define a `filter.<name>.clean` command; `.gitattributes` binds that filter to
files; `.git/hooks/*` runs on ordinary Git operations. Writing one of them is
classified `WriteFs`, but its consequence is `Exec` at a time and under an
authority the approving human never saw. The general principle:

> A write is an execution proposal whenever the bytes written are read as a
> program by any effect the runtime can later take. The footprint that
> authorizes such a write must be judged against the authority of the effect it
> arms, not the authority of writing a file.

`nom` does not infer this class; it enumerates it. The implementation refuses
`.git` as a path component at any depth and in either case, in validation and
again in the platform layer, and escalates any dot-prefixed component from an
automatic decision to an approval. Both are lists, and a list can be
incomplete: a build file that a verification command later executes, or a
`.envrc` that a shell hook sources, is the same class and is currently caught
only by the dotfile escalation. Closing this properly requires the effect
classifier to name the paths each effect *reads as program text*, so the
arming write inherits that effect's decision. That mechanism does not exist.
Until it does, the guarantee is a maintained enumeration, and its coverage is
exactly the list.

The schemas shown to a work unit limit what it can conveniently propose, but
they confer no authority. Current policy authorizes the concrete validated
proposal and its transition-specific preconditions.

### 11.3 Validation, containment, and observation

These are separate axes:

```text
Validation:  parsed arguments satisfy semantic constraints
Containment: Capability | Sandbox | Opaque
EffectState: Prepared(binding) | AbortedBeforeStart(reason)
             | Started(binding, adapter_identity) | Observed | InDoubt
             | Reconciled
```

A capability-contained reader receives only a scoped directory handle. A
sandboxed subprocess is constrained by an OS boundary. An arbitrary unsandboxed
shell command is opaque: its arguments can be validated, but its actual effects
cannot be contained from the declared footprint.

Observation improves audit but does not retroactively contain an effect.
Validation is required in every case but is not itself containment.

### 11.4 Useful domain types

Rust newtypes can make dangerous ambiguities harder to express:

- `WorkspacePath`
- `ExistingFile`
- `CreatablePath`
- `Program`
- `Argv`
- `HttpsUrl`
- `AllowedHost`
- `GitRef`
- `ContentHash`
- `IdempotencyKey`
- `Secret<T>`
- `NonEmpty<T>`
- bounded sizes, counts, and durations

Constructors validate invariants and remain private where appropriate.

### 11.5 File writes

A file mutation should generally include:

- a workspace-relative capability-safe path;
- an expected before hash or explicit creation precondition;
- the intended content or patch;
- a maximum size;
- an idempotency key;
- the work request and user event that caused it.

Execution should be atomic where the platform permits it. The receipt records
before and after hashes, actual path, byte counts, and errors.

Canonicalization alone does not prevent symlink or time-of-check/time-of-use
attacks. Filesystem access should eventually use directory capabilities or
open-at-style operations and an OS sandbox.

### 11.6 Process execution

Commands should use a validated program and argument vector rather than shell
string concatenation. Environment modifications, working directory, timeout,
output bounds, and network policy are explicit.

Arbitrary shell execution remains a high-authority escape hatch. Labeling it
with an `Exec` effect does not make it safe. Without an effective OS sandbox its
footprint is declared/opaque. It requires policy, bounded output, and usually
user approval; containment claims require sandbox verification.

### 11.7 In-doubt effects and recovery

Exactly-once execution cannot be guaranteed for arbitrary external effects.
The process may crash after the operating system or remote service performs an
effect but before `EffectObserved` commits.

Recovery begins from the durable attempt state:

```text
EffectPrepared
  ├→ EffectAbortedBeforeStart
  └→ EffectStarted
       ├→ EffectObserved
       └→ EffectInDoubt
             └→ EffectReconciled
```

Cancellation and start compare-and-swap the same prepared attempt.
`EffectAbortedBeforeStart` is committed atomically with cancellation when
cancellation wins; binding mismatch, failed preconditions, expiry, revocation,
and missing exact adapter identity use the same terminal state with different
recorded reasons. Its already consumed authorization remains auditable. If
start wins, cancellation may request best-effort adapter interruption, but the
attempt must still end as observed or in doubt rather than being relabeled as
never started.

`EffectInDoubt` is a durable state, not a missing record. The first release
needs two recovery classes:

- reconcile safely from an idempotency key or observed current state;
- require manual decision and never retry automatically.

Local file replacement can often reconcile through before/after hashes. A
remote API should use provider idempotency support when available. An arbitrary
shell command may be impossible to reconcile safely and must remain in doubt
until inspected.

`EffectInDoubt` means no adapter is currently running, so it does not by itself
occupy the one-active-adapter slot forever. Its declared footprint remains an
unresolved conflict: later effects whose safety depends on that state are
blocked or revalidated, while unrelated work may continue.

An in-doubt state does not automatically resume the model as either success
or failure. A reducer-accepted `EffectReconciled` event records either safely
observed state or an explicit human classification and atomically consumes the
matching waiting await record and creates its next obligation. If
that continuation was cancelled, reconciliation remains evidence and creates
no task-advancing obligation.

### 11.8 Receipts

Observed receipts are first-class artifacts. A receipt should capture:

- the proposal and authorization IDs;
- the tool and schema version;
- validated arguments, with secrets redacted;
- declared footprint, containment mechanism, and any observed post-state;
- start and completion state;
- output artifact or structured error;
- relevant before and after hashes;
- resource usage;
- whether rollback or retry is safe.

Receipts make effects inspectable without relying on model narration.

### 11.9 The human in the authorization path

Everything above describes machine-to-machine authority: a typed proposal, a
policy decision, a digest, a single-use authorization, a durable start. None of
it says who reads the proposal. `AwaitingApproval` suspends the invocation and
names an approval request, and the design's whole safety story is that some
decisions require a person, so that person is part of the authority chain and
must be specified with the same care as the digest.

The requirement is that the operator decides on the runtime's own typed
interpretation of the proposal, never on the model's account of it. Those are
different objects. The model's raw tool call is untrusted text; the validated
arguments, resolved effects, and containment are what the digest actually
binds. A prompt that shows the first while gating the second inverts the
architecture at the last step: the human authorizes a value they were never
shown, using evidence supplied by the party whose authority is in question.
Without projecting the runtime's own normalized path and resolved effects, a
raw model proposal can obscure sensitive targets such as `.git` paths behind an
innocuous summary.

So the projection that reaches an approving human must satisfy:

- it derives from validated state, not from the raw proposal artifact;
- it names the tool, its schema, every normalized argument, the declared
  effects, and the containment kind;
- it is bounded, because an approval prompt that scrolls is an approval prompt
  that is not read: large arguments are content-addressed references and the
  reference is what appears;
- it is the same value in every client, because `nom pending` and the TUI
  render one projection.

`client-pending` version 2 does this, and the pending bar renders it before a
grant is possible. What remains unmodelled is the human side of the loop:
`nom` has no notion of approval fatigue, no rate limit on how many approvals a
single provider turn may request, and no way to express that a person approved
one instance of a pattern rather than the pattern itself. The mechanism
guarantees that the person saw the authoritative value, not that they read and
understood it.

### 11.10 Limits of the guarantee

The audited reducer and dispatch boundary can guarantee that registered built-in
operations do not reach execution before validation, policy authorization, and
durable preparation/start. A host language may strengthen how this property is
encoded, but the guarantee ultimately depends on the dispatch boundary. It
cannot prove:

- that the user's high-level goal was interpreted correctly;
- that a tool implementation has no bugs;
- that an allowed shell command is benign;
- that an external service tells the truth;
- that an external provider bills no more than the authorized estimate;
- that a summary faithfully captures every nuance;
- that a model will not produce harmful text;
- that a person who granted an approval read and understood the projection they
  were shown;
- that the enumerated set of paths carrying executable authority (11.2) is
  complete;
- progress when an adapter never returns, no watchdog fires, and recovery never
  runs;
- progress while the durable store is permanently unavailable or the driver
  unfairly withholds a continuously ready obligation;
- automatic progress from a manual-only in-doubt effect without a user
  decision;
- safe concurrent writers outside the declared exclusive local-session model.

The type boundary should make its real guarantees strong and its non-guarantees
explicit. Registered adapters, the store, the command authenticator, and the
single-writer lock are part of the trusted computing base; arbitrary extension
code that bypasses them is not a built-in effect.

## 12. Serialized baseline and optional work concurrency

The first backbone serializes reducer commits through one deterministic durable
obligation queue and permits one active effect adapter at a time. Provider
attempts, including folds, are asynchronous and may be in flight while the
reducer accepts later commands; this is I/O concurrency, not parallel cognitive
ownership. The baseline needs no lease system, generalized scheduler, or
parallel-writer protocol. Durable append order determines replay.

The first release permits exactly one local process to open a session for
writing. It holds an OS/store-backed exclusive lock for the process lifetime,
and a second writer fails closed rather than taking over. An old live process
therefore cannot dispatch after a recovery writer opens the same session. A
future multi-process or networked runtime would require leases, fencing tokens,
and adapters that honor them; those guarantees are not claimed here.

Cancellation follows the owned-control transition in Section 7.4: the scope
marker prevents new task advancement, durable `CancelWork` obligations close
each running attempt through its explicit `on_cancel` branch, durable
`CancelAwait` obligations close workflow-owned waits through their target's
explicit cancellation action, and `CancelFold` closes in-scope background
folds. Prepared provider and effect attempts become terminal-before-start
states, and unused authorization is revoked. Started adapters receive
best-effort cancellation but still publish conclusive or uncertain outcomes.
Administrative recording, cleanup, and reconciliation remain legal in a
cancelled scope; late evidence cannot consume a cancelled await record or
strand its already-closed control owner.

Typed parallel model work uses explicit child attempts and a durable `All`
join. One-shot compare-and-swap ensures that cancellation and join completion
cannot both advance the same continuation. The effect dispatcher remains
serialized, so cells do not become an implicit parallel-writer protocol.
Parallel worktrees, quorum joins, and distributed leases require their own
demonstrated use cases.

## 13. Static routing before learned routing

A transparent, immutable table maps each `WorkKind` to a provider/model,
context policy, tool schemas, output limit, pessimistic price snapshot, and
optional cellular-division policy. Budgets at session, request, and attempt
scope authorize bounded exposure rather than promising exact provider billing.

Division is already cost- and funding-aware without pretending to be learned.
It requires every child route in the same configuration generation, reserves
each child's pessimistic minimum plus synthesis, conserves the parent's
remaining allocation, and compares the split estimate with the route's
configured maximum ratio over one unsplit request. Failure of any check returns
the ordinary single route. The runtime records reservations, unsettled
exposure, tokens, cache observations, latency, reported cost, and verification
outcome. A future learned policy is justified only if those measurements show a
better verified outcome per cost or latency; “do not split” remains a first
class result.

That test is a cost-ratio comparison, and cost is not the only thing division
changes. `evaluate-join` releases only when every child has reached a terminal
outcome and takes the failure branch unless every child succeeded, so a split
request is all-or-nothing. If a single attempt succeeds with probability `p`,
an `n`-way split succeeds with roughly `p^n`: `n` independent chances to lose
the parent and everything already spent on its siblings. Division is therefore
a cost-versus-reliability tradeoff whose reliability side is monotonically
worse as `n` grows, and section 13's admission test has no term for it.

`nom` does not model `p` because per-attempt success probability is unknown in
advance, which is why routing stays static until measurements exist. The
measurements the runtime already records (verification outcome per request,
terminal reason, and reserved-versus-settled exposure) are enough to estimate
joint success rate per child count after the fact, which is what a learned
policy would need. Two consequences follow for the current design. First, the
maximum-ratio check bounds the cost of a split rather than proving a split is
worthwhile. Second, the all-or-nothing join is a design choice rather than a
necessity: a partial-success join that released with the children that
succeeded and let the parent decide would trade the reliability cliff for a
harder synthesis contract. Neither is implemented yet, and the reliability
tradeoff remains explicit.

## 14. Storage and replay

### 14.1 Store abstraction

The implementation uses SQLite as the first authoritative store. Tests use
temporary SQLite databases rather than a semantically weaker in-memory
substitute, so transaction, locking, replay, and publication behavior are
exercised from the beginning.

The store must support:

- atomic append of a reducer-approved event batch, its durable outbox rows, and
  any causing command binding/result;
- monotonic sequence assignment;
- command-ID/digest binding and exact-result deduplication;
- an exclusive single-writer session lock for the supported local runtime;
- crash-safe artifact publication and get by digest;
- schema version discovery.

Every outbox row is derivable from its causing event and obligation ID, and
every consumption is represented by a later event. The outbox table is therefore
a rebuildable ready index, not unique workflow truth. A committed transition can
never exist without its required successor obligation, and an obligation cannot
appear without the transition that authorized it.

Subscriptions can be added for a UI; snapshots can be added if replay
measurements require them. Neither is part of the first correctness path.

### 14.2 Durable format

SQLite in WAL mode stores events, bindings, obligations, indexes, and the
initial bounded content-addressed artifacts. Artifacts are published and
integrity-checked before domain events may reference them. This keeps the first
implementation's crash boundary small; moving large blobs to files is justified
only by measurements and must preserve the same publish-before-reference
contract.

Regardless of format:

- event payloads are versioned;
- each canonical control datum is bounded before and during decoding (currently
  1 MiB UTF-8, 100,000 nodes, depth 1,024, and 4,096 integer digits), while
  larger content is carried by separately bounded artifacts;
- tagged wire/log data is decoded once into immutable entity, event,
  obligation, validated-proposal, and high-arity command records; projection
  access does not repeatedly validate and hash positional lists;
- provider transport credentials remain adapter-local; user/model arguments
  are durable evidence and must not be treated as a secret channel;
- canonical model messages, tool proposals, context nodes, and fold
  source artifacts remain available while referenced by active history;
- transport evidence is bounded independently from semantic artifacts;
- migrations are testable against fixture databases.

If measurements justify a file-backed artifact store, an event may reference a
new file only after this publication protocol succeeds:

```text
write bounded bytes to a store-owned temporary file
  → compute and verify digest + length while writing
  → flush and durability-sync the file
  → atomically install it at its content-addressed final name
  → durability-sync the containing directory where the platform requires it
  → construct DurableArtifactId
  → commit the referencing events + outbox rows
```

The event transaction validates that every required `DurableArtifactId` exists
with the expected digest and length. Constructors for that type are private to
the publication boundary. A crash before the event commit may leave a complete
unreferenced orphan; it cannot leave a committed event pointing to a partially
published blob. If the final digest already exists, publication verifies and
reuses it. Platform adapters must test the actual rename/sync guarantees they
claim.

The current SQLite store retains every published artifact; it does not claim a
garbage collector. Any future retention pass must first prove reachability,
represent later corruption or intentional unavailability explicitly, and never
delete active control, provider-interpretation, or fold-provenance artifacts.

### 14.3 Replay

Replay reconstructs:

- stable session identity and active work;
- pending and consumed workflow continuations;
- waiting, consumed, and cancelled await records;
- pending and consumed durable obligations;
- the shared lineage and active memory head;
- outstanding approvals;
- prepared, aborted-before-start, started, observed, in-doubt, and reconciled
  effect attempts;
- prepared, cancelled-before-start, started, completed, failed,
  cancelled-after-start, and lost provider attempts;
- artifact references;
- provider usage and cache observations.

Replay itself only applies accepted events. After replay acquires the exclusive
session lock, one deterministic recovery input records any state
reclassification and creates required obligations. After that recovery
transition:

- observed effect outcomes remain observed;
- a prepared effect that never started retains its durable start obligation, or
  becomes `EffectAbortedBeforeStart` if cancellation won;
- a started effect without a durable observation becomes `EffectInDoubt`;
- an in-doubt effect remains unresolved until a durable
  `EffectReconciled` event;
- a prepared provider attempt retains its dispatch obligation, or becomes
  `CancelledBeforeStart` if cancellation won;
- a started provider attempt without a durable response becomes `ProviderLost`;
  its durable next action terminally closes its work/fold owner;
- every terminal provider attempt retains its `ApplyProviderNext` obligation
  until the recorded consumer action is applied;
- unused authorization can be revoked or expire;
- pending workflow continuations remain available until exactly one typed
  branch consumes them;
- consumed workflow continuations and await records cannot run
  again;
- running work becomes recoverable;
- a requested scope cancellation retains deterministic `CancelWork`,
  `CancelAwait`, and `CancelFold` obligations until every owned running attempt,
  workflow-owned wait, and in-scope background fold reaches a terminal state;
- pending internal obligations are safely redelivered by obligation ID;
- a pending fold provider attempt follows the same provider-attempt rules as any
  other call;
- an unpublished temporary artifact is ignored; a durably published orphan is
  safe to garbage-collect only after reachability analysis, and every committed
  required reference already names a published artifact.

Within one live process, recovery and close share the driver's lock. Recovery
is rejected while an adapter is live or its conclusive completion is queued;
the queued completion must be reduced before absence can be classified as loss.
Runtime artifact publication shares that same lock, so SQLite close cannot race
a client publication.

Accepting a terminal awaited outcome, consuming its matching await record, and
creating the next obligation are one atomic batch. There is therefore no crash
window in which `EffectObserved`, `EffectReconciled`, or `ToolRejected` is
durable but the corresponding continuation advance exists only in memory.

## 15. Provider boundary

### 15.1 Provider trait

The core depends on a narrow provider abstraction supporting:

- bounded terminal responses, with optional transient progress outside the
  event log;
- structured tool proposals;
- cancellation where available;
- usage and cache telemetry;
- deterministic request recording with secret redaction.

`compile(ContextSpec)` owns provider-specific request construction;
`invoke(ProviderRequest)` owns transport. Both return data to the driver and
never mutate authoritative state.

Compilation produces a canonical request artifact before dispatch. It contains
the exact serialized semantic messages, roles, tool schemas, output limit, and
provider format; its artifact reference supplies the request hash. Transport
credentials remain adapter-local and are never copied into the request artifact
or ordinary events. An adapter whose protocol requires secrets in the body
would need a separate redacted-wire contract before it could be registered.

### 15.2 Durable provider attempts and cost exposure

A provider call has one owner, a total terminal outcome, and an explicit
continuation:

```rust
struct ProviderAttempt {
    id: ProviderAttemptId,
    consumer: ProviderConsumer,
    next: PendingNextMarker,
    state: ProviderAttemptState,
}

enum ProviderConsumer {
    WorkTurn { attempt: WorkAttemptId },
    FoldGeneration { request: FoldRequestId },
}

enum ProviderAttemptState {
    Prepared { request: DurableArtifactId, reservation: ReservationId },
    CancelledBeforeStart,
    Started { dispatch: DispatchId },
    Completed { response: DurableArtifactId, usage: Option<UsageReport> },
    Failed { error: ProviderError, usage: Option<UsageReport> },
    CancelledAfterStart { usage: Option<UsageReport> },
    Lost { reason: LossReason, unsettled: ExposureId },
}

enum ProviderNext {
    InterpretWorkResponse { attempt: WorkAttemptId },
    ValidateFoldCandidate { request: FoldRequestId },
    FinishWork {
        attempt: WorkAttemptId,
        outcome: WorkTerminalOutcome,
    },
    CloseFold {
        request: FoldRequestId,
        outcome: FoldTerminalOutcome,
    },
    SuppressLateEvidence,
}
```

`ProviderPrepared` commits the exact compiled request artifact, consumer,
single-shot next marker, adapter identity, and cost reservation before creating
a dispatch obligation. `ProviderStarted` consumes that obligation before
transport begins. If the process crashes after `ProviderStarted` without a
conclusive terminal record, recovery records `ProviderLost`; it does not report
zero cost or redispatch the same attempt. A provider idempotency key is used
when the API supports one, but correctness and accounting do not assume that it
prevents duplicate billing.

Every terminal transition compare-and-swaps the same provider and its single
pending next marker. In one transaction it records the terminal state, updates
the exposure ledger, and creates one durable `ApplyProviderNext` obligation.
`Completed` selects response interpretation or fold validation. Conclusive
HTTP/transport failure selects `Failed`; confirmed cancellation selects
`CancelledBeforeStart` or `CancelledAfterStart`; an unobserved started attempt
selects `Lost`.

Each durable `ProviderAttempt` is single-shot in the reducer: once started, it
reaches one terminal outcome, and an ordinary work-provider failure,
cancellation, or loss closes its owner through an explicit typed terminal
outcome rather than spawning another durable work attempt. Inside the live
OpenAI HTTP transport adapter, transient pre-completion wire errors and
retryable HTTP statuses (`408`, `429`, and `5xx` except `501`/`505`) may be
retried within that single attempt up to `NOM_PROVIDER_MAX_ATTEMPTS` total
attempts (default `3`; `1` disables transport retries) with jittered backoff
(`NOM_PROVIDER_RETRY_BASE_MS`, honoring `Retry-After` up to 60 seconds).
Cancellations, oversized responses, deterministic `4xx` errors, and post-POST
processing failures are never retried, and only the deciding response is
published as durable evidence. Fold generation additionally has a bounded
durable retry machine in the reducer because permanent compaction failure would
eventually destroy session liveness: transient fold failure may schedule two
new fold/provider attempts with recorded backoff; deterministic or exhausted
failure exposes an explicit principal retry command. Every durable fold retry
has a new fold ID, provider attempt, reservation, attempt number, configuration
generation, and durable transition.

Completed, failed, cancelled, watchdog-lost, and recovery-lost inputs
compare-and-swap the same provider attempt. Exactly one terminal branch wins. A
late response may add evidence and reconcile unsettled exposure, but it cannot
change the terminal state or create a second `ApplyProviderNext`.

Delivering `ApplyProviderNext` is safely redeliverable. A terminal work action
atomically changes the owning running attempt, consumes its
failure/cancellation workflow branch, and creates that branch's obligations. A
terminal fold action records a failed or superseded fold. Thus provider loss,
failure, and cancellation cannot leave a work or fold ownerless.

Applying any next action first compare-and-swaps the still-pending obligation
and checks that its consumer remains live in a non-cancelled scope. If work or
fold cancellation already won, the reducer records the next action as
suppressed late evidence and creates no interpretation or task-advancing
dispatch. This is how a provider completion racing with cancellation remains
total without reopening the owner.

Response interpretation is total as well: a completed answer terminally
finishes work, a valid proposal creates its typed await/control records, and a
malformed or unsupported completed response terminally fails work. Fold
validation reaches activated, rejected, or superseded. Consuming
`ApplyProviderNext` may never leave the same live owner waiting on an
unrepresented decision.

The budget ledger distinguishes:

```text
reserved authorized exposure
known settled cost
unsettled exposure from lost attempts
unknown actual cost
```

Before preparation, the conservative cache-miss input charge, maximum output
charge, fixed request charges, and current rate snapshot must fit within an
authorized exposure ceiling. A predicted cache hit never reduces the
reservation. If price or maximum charge cannot be bounded, policy must reject
the attempt or obtain an explicit user-authorized ceiling. Providers can still
report late, incomplete, or unexpectedly high charges; the runtime records that
fact honestly.

`Completed`, `Failed`, and conclusively observed cancellation settle the
reservation against available usage and release only known unused exposure.
`Lost` and terminal outcomes with unknown usage move the unresolved amount to
unsettled exposure. A durable `ProviderChargeReconciled` event, backed by billing
evidence, settles it; an authenticated `ExposureReleased` decision records the
principal, policy, and reason for releasing it without evidence. Until one of
those events, the exposure is unavailable to another attempt. This may
conservatively stop work, but it cannot silently spend the same budget twice.

### 15.3 Fake provider

A deterministic fake provider is a first-class requirement. It should be able
to:

- return scripted text or tool proposals;
- report chosen token/cache values;
- complete, fail, confirm cancellation before/after start, or truncate;
- hang or lose an outcome after `ProviderStarted`;
- emit late usage/billing reconciliation evidence;
- produce malformed proposals.

Most runtime tests should use the fake provider.

### 15.4 Folding uses the same path

A fold is an ordinary provider request with a different validated input/output
schema and the same preparation, reservation, dispatch, and total terminal
states. A completed outcome selects `ValidateFoldCandidate`; failure,
cancellation, or loss selects an explicit terminal fold action. The reducer
alone validates and activates a candidate. Extracting a
separate fold adapter is justified only when a second implementation requires a
genuinely different boundary.

## 16. Implementation language

The architecture does not force one host language. CPS makes Scheme an obvious
candidate, while typed authority, deployment, and systems integration make Rust
an obvious candidate. The project chose against the backbone's actual
requirements rather than aesthetic alignment alone. The UI is a
replaceable projection and carried little weight in this choice.

Maintainer preference is one of those requirements. The hardest and most novel
part of `nom` is its control and context model. A language that lets the primary
maintainer express and inspect that model directly may reduce conceptual bugs,
encourage experimentation, and make the implementation more coherent. Elegance
is not sufficient, but neither is it superficial here.

The product boundary should absorb the choice:

> Optimize the implementation language for the people building `nom`; optimize
> the release artifact for the people using it.

Users should not need to know or care that the core is written in Scheme.

### 16.1 CPS does not require native continuations

Scheme and Racket can capture runtime continuations directly. That is valuable
for expressing and exploring control operators. It does not remove `nom`'s need
for defunctionalized durable continuations.

`nom` must persist a suspended computation across:

- process termination;
- provider disconnection;
- application upgrades;
- event replay;
- potentially different machines;
- model or provider changes.

A captured language-runtime continuation should not be assumed portable,
serializable, schema-versioned, inspectable, or safe to resume after external
resources change. It may close over stack frames, dynamic parameters, ports,
locks, or other process-local state. Even in a continuation-native host, the
durable boundary therefore remains a typed data representation.

The host language influences how elegantly that representation and its
interpreter can be written. It does not eliminate the representation.

### 16.2 The case for Typed Racket

If "typed Scheme" is pursued, [Typed
Racket](https://docs.racket-lang.org/ts-guide/index.html) is the clearest
candidate to prototype first. It provides gradual static typing, unions,
recursive types, polymorphism, pattern matching, and occurrence typing while
retaining Racket's language-building facilities. Racket provides first-class,
prompt-delimited, and composable [continuation
operators](https://docs.racket-lang.org/reference/cont.html).

Advantages for `nom` include:

- CPS, suspension, handlers, and interpreters can be expressed directly.
- Algebraic data and recursive control structures are concise.
- The REPL supports rapid semantic experiments.
- Macros can remove boilerplate from event and continuation definitions.
- Symbolic transformations, prompt compilation, and policy DSL experiments are
  natural.
- The reference semantics may remain close to the theory.

Costs and risks include:

- Native continuations still do not replace durable continuation records.
- Gradual typed/untyped boundaries require deliberate contracts and review.
- Ordinary types do not provide Rust-like affine consumption of a single-use
  authorization value.
- A macro-heavy implementation may become harder for contributors to inspect
  than an explicit state machine.
- The ecosystem path to OS sandbox integration and low-level capability-safe
  filesystem operations is indirect.
- Racket can create and distribute executables, but its [stand-alone packaging
  model](https://docs.racket-lang.org/raco/exe.html) includes runtime and
  support-library considerations that differ from a typical Rust binary.
- A separate native client introduces process supervision, protocol versioning,
  packaging, and cross-platform lifecycle behavior, although those costs belong
  to a later UI decision rather than the initial backbone.

Typed Racket makes the semantic model pleasant. That benefit must be compared
to operational complexity and authority guarantees, not to Rust syntax alone.

### 16.3 Chez Scheme and GNU Guile

Racket is not the only Scheme-family option. Chez Scheme and GNU Guile are
leaner candidates, but neither provides a Typed Racket-style static type system.
Choosing one therefore separates two questions that "typed Scheme" initially
combined:

1. Is Scheme's control and metaprogramming model valuable for the runtime?
2. How much static enforcement is required in the host language?

#### Chez Scheme

[Chez Scheme](https://github.com/cisco/ChezScheme) is the strongest production
Scheme candidate for an initial spike:

- Its current runtime sources support Windows, macOS, Linux, the major BSDs,
  and several architectures, including x86-64 and AArch64.
- It compiles to optimized native code, supports whole-program compilation,
  first-class continuations, threads, non-blocking I/O, and a C foreign
  interface.
- It is Apache-2.0 licensed.
- Current releases provide a Windows installer, and binary Homebrew packages
  are available for supported macOS and Linux hosts. The current official
  Windows release artifact is Intel-targeted, however, so Windows-on-Arm is a
  source/build capability to prove in CI rather than a supported artifact to
  assume from the architecture list.

The distribution story still requires work. Chez applications depend on its
runtime; its [application-distribution
documentation](https://cisco.github.io/ChezScheme/csug/csug.html) describes
building and packaging that runtime or embedding its kernel. Whole-program
compilation should not be mistaken for proof that every target yields one
dependency-free artifact. Release engineering must verify the actual files,
dynamic-library dependencies, startup behavior, and cross-compilation process.

The larger architectural issue is static typing. Chez is a dynamically typed
Scheme. Records, constructor discipline, predicates, and boundary validators
can improve safety, but they do not provide Rust's compile-time ownership or
Typed Racket's general static checking. A new type checker or internal type DSL
would be a product inside the product and is explicitly out of scope.

#### GNU Guile

[GNU Guile](https://www.gnu.org/software/guile/) has attractive systems
facilities:

- modules for POSIX operations, networking, HTTP, pattern matching, and an FFI;
- a mature extension-language model;
- threads and a separate fibers ecosystem;
- straightforward C embedding through `libguile`;
- broad availability in Unix-like package managers.

For consumer installation, its current official [download
guidance](https://www.gnu.org/software/guile/download/) primarily recommends
system packages and otherwise distributes source tarballs. Windows code paths
exist, including MinGW conventions documented by the manual, but the official
download path does not provide the same obvious current native Windows
installer as Chez. Guile also brings a runtime and several native dependencies,
and production HTTPS commonly adds further TLS bindings and certificate
configuration.

Guile is explicitly dynamically or "latently" typed in its [reference
manual](https://www.gnu.org/software/guile/manual/html_node/Dynamic-Types.html).
Its compiler's internal type recovery does not constitute a static application
type system. Its core library is LGPL-3.0-or-later, while optional components
may have different licenses, so a redistribution plan would require a
dependency-by-dependency license review.

#### Preliminary comparison

| Criterion | Typed Racket | Chez Scheme | GNU Guile | Rust |
| --- | --- | --- | --- | --- |
| Static application types | Strongest Scheme option | No | No | Strong |
| Native continuation experimentation | Excellent | Excellent | Good | Explicit simulation |
| Durable continuation records | Must implement | Must implement | Must implement | Must implement |
| Windows release path | Official packaging; footprint must be measured | Current Intel installer; Arm must be proven | Weakest of these candidates | Mature toolchain; product dependencies still matter |
| macOS/Linux packages | Strong | Good | Good | Strong |
| Consume-once authority types | Runtime discipline | Runtime discipline | Runtime discipline | Ownership-assisted |
| Runtime/toolchain required for users | Must bundle | Must bundle | Must bundle | Normally no |

This table describes starting conditions, not a benchmark result. In
particular, "strong" distribution claims must be validated by building and
installing `nom` artifacts on clean target systems.

#### Where the guarantees actually live

The host language is only one enforcement layer. The comparison must not credit
a language with invariants that actually depend on a transaction, validator, or
OS boundary:

| Invariant | Rust | Typed Racket | Chez Scheme | Authoritative mechanism |
| --- | --- | --- | --- | --- |
| Closed event/work variants are handled | Compile-time exhaustiveness | Static checking where code remains typed | Generated/runtime coverage checks | Conformance tests and versioned decoding |
| Invalid decoded state is rejected | Runtime validation behind typed constructors | Contracts plus typed constructors | Runtime validators plus hidden constructors | Versioned boundary validator |
| An authorization handle is not casually reused in one process | Ownership-assisted | Runtime discipline | Runtime discipline | Atomic authorization-consume and effect-prepare transaction |
| A workflow continuation advances at most once | Not a type-only guarantee | Not a type-only guarantee | Not a type-only guarantee | Compare-and-swap event-store transition |
| A filesystem/process effect stays inside its footprint | Not guaranteed by a struct | Not guaranteed by a contract | Not guaranteed by a record | Capability-aware implementation and, where needed, OS sandbox |
| An external effect happens exactly once across a crash | Generally unprovable | Generally unprovable | Generally unprovable | Observation followed by safe reconciliation or human decision |

This makes the first experiment specifically **Chez versus Rust**, not
"statically typed Scheme versus Rust." Typed Racket is useful as a semantic
reference, but the lean Scheme candidate deliberately trades its static type
system for deployment size, runtime simplicity, and maintainer fit. The
experiment must decide whether that trade remains worthwhile once all
authoritative runtime checks are present.

If Scheme is selected for production, Chez currently deserves evaluation before
Guile because it has broader explicit native platform support, a clearer Windows
story, a permissive license, and a high-performance compiler. Guile becomes more
attractive if extensibility through its existing GNU ecosystem outweighs
Windows and bundling friction.

### 16.4 The case for Rust

Rust does not expose general first-class continuations. Its enums and pattern
matching are nevertheless a strong fit for defunctionalized continuations:
each continuation form is explicit, closed, serializable, and exhaustively
handled. Rust's ownership system also makes consume-once authorization and
resource lifetimes easier to encode.

Rust's `async` blocks compile ordinary source into resumable
[futures](https://doc.rust-lang.org/stable/book/ch17-01-futures-and-syntax.html).
Those in-process futures are not durable either, so the same rule applies:
application-level suspension points must be explicit records. Rust futures
handle live I/O concurrency; the continuation graph handles durable workflow
control.

Advantages for `nom` include:

- Algebraic enums and exhaustive matching for events, outcomes, and
  continuation states.
- Ownership and visibility controls for authorization tokens.
- Strong library support for async I/O, HTTP, SQLite, filesystem operations,
  process control, serialization, and terminal applications.
- A mature cross-platform release toolchain and predictable resource use.
- Explicit code around security-sensitive effects.

Costs and risks include:

- Continuation interpreters and state transitions are more verbose.
- Async ownership and trait boundaries can slow experimentation.
- Macro facilities are less fluid for language-oriented prototypes.
- A poorly designed Rust model can bury the theory under types, lifetimes, and
  framework plumbing.
- Compile time and refactoring friction may discourage exploration before the
  control algebra is understood.
- Distribution is not automatically a single portable binary: TLS backends,
  SQLite linkage, PTYs, credential stores, libc targets, filesystem watching,
  and sandbox integrations can add target-specific native dependencies. The
  same clean-machine artifact tests therefore apply to Rust.

### 16.5 Mixed approaches

Do not begin with a split-language backbone. FFI or a child process adds schema,
lifecycle, packaging, and debugging costs before it solves a demonstrated
problem. A narrow Rust effect adapter is permitted only if the real headless
slice proves that Chez cannot meet a required platform or containment boundary
cleanly. The UI remains independently replaceable through commands and events.

### 16.6 Decision result

The paired experiment completed before the production backbone was built. Chez
and Rust implemented the same one-shot transition kernel, boundary decoder,
replay validator, authorization failures, and canonical fixtures. Both
produced relocatable artifacts on the development host. That experiment remains
recoverable from repository history; it is not a maintained product target.

Chez was then tested against the systems work that could have reversed the
choice. The implemented backbone now contains:

- the full durable reducer and replay projection;
- real SQLite transactions, locking, artifacts, and recovery;
- libcurl-based OpenAI-compatible HTTPS with bounded responses and live
  cancellation;
- POSIX path, atomic-write, argv-process, process-group cancellation, and Git
  adapters;
- deterministic callback/script providers and all semantic projections;
- whole-program compilation and a relocatable Petite consumer bundle.

Chez remains the backbone language because the semantic core stayed direct
after those real boundaries were added. Maintaining the comparator would add
schema, lifecycle, packaging, and debugging work without a dependency in the
final effect, so it was removed once the decision was made.

This result does not manufacture platform evidence. The current packaged
artifact and complete suite are proven on the development Linux host; the
authority adapter names Linux/macOS libc interfaces and fails closed elsewhere.
Each public release target still needs clean-machine artifact, dynamic-library,
Unicode-path, HTTPS, SQLite, process, and cancellation tests. A narrow Rust host
or adapter is justified only if one of those required boundaries cannot be
implemented honestly in Chez. It is not a pre-emptive layer.

### 16.7 Backbone implementation style

Chez's elegance should reduce machinery rather than decorate it. The backbone
is a set of narrow libraries, not a framework:

- keep durable wire/log values as small versioned tagged lists for portable
  canonical storage, pattern-match them once at a boundary, and construct
  explicit immutable records for structured internal computation;
- make pattern matching, not positional `car`/`cadr` chains, the normal way to
  read closed transition cases;
- express the driver and continuation interpreter as proper tail-recursive
  loops so long sessions do not become nested callback towers;
- keep constructors that establish trusted identities at runtime/adapter
  boundaries, treat their low-level importers as trusted, and route all decoded
  data through versioned validators;
- return explicit transition batches and durable obligation specifications
  instead of mutating distant module state;
- keep I/O, clocks, IDs, provider responses, and storage failure at injected
  adapter boundaries;
- keep OS imports out of the pure libraries and audit the small adapter import
  boundary; Chez module discipline supports review but is not a capability
  proof against arbitrary source code;
- split libraries only when a dependency or authority boundary is already
  visible in working code.

Chez does not need a novel type language to imitate Rust. Use a small,
inspectable pattern-matching facility, ordinary records, predicates, and
constructor discipline. A macro is justified only after repeated boilerplate
obscures the transition logic; its expansion must remain ordinary readable
Scheme. Native continuations may simplify local control experiments, but durable
suspension remains explicit data.

The desired reading experience is a sequence of small transformations:

```text
(step state input)
  → events + durable-obligations

(drive state durable-ready external-completions)
  → call step
  → atomically commit events + outbox rows
  → deliver one internal obligation, or commit Started and launch one adapter
  → accept later adapter completion as input
  → tail-call drive
```

Adapter launch registers non-blocking I/O or a bounded worker and returns to the
loop; it does not wait inside the reducer path. `step` never invokes `drive`;
the reducer does not own scheduling. Begin with records plus `case` or one small
existing matcher, hand-write the first validators, catch exceptions only at
adapters, and never serialize native continuations. Avoid a type DSL, actor
framework, object hierarchy, monad stack, or generic effect system.

### 16.8 UI-independent boundary

The backbone exposes commands and semantic events. A CLI, TUI, server, test, or
embedded client consumes the same boundary. It may project message and reaction
state, work progress, transient adapter notices, approvals, cost, and cache
evidence, but the core contains no Ratatui, terminal layout, styling, keyboard,
or frame state.

## 17. Required invariants

The first implementation should write these invariants down as tests before
optimizing behavior. Safety properties below are unconditional within the
declared single-writer runtime and trusted boundaries. Every conditional
liveness claim below shares two assumptions: the durable store eventually
accepts the required transaction, and the driver fairly and eventually delivers
each continuously ready durable obligation to the reducer. It additionally
names whether progress requires an adapter response, watchdog input, recovery,
or user decision. A permanently unavailable store or unfair driver can stop
progress without violating safety. Manual-only reconciliation deliberately has
no automatic liveness guarantee.

### 17.1 Event and replay invariants

- Replaying the same valid event sequence produces the same reduced state.
- Oversized strings, bignums, aggregate data, and excessive nesting are
  rejected before they can become an event or replayed projection.
- Event IDs are unique.
- Store sequence numbers are monotonic.
- An event never refers to a future event.
- Supersession does not erase history.
- Every artifact required by a newly committed event was fully published,
  digest/length verified, and durability-synced before the referencing
  transaction. A later explicit corruption record may mark it unavailable, but
  active control, provider, and fold references are never retention-deleted.
- A reducer transition's events and required durable obligations commit
  atomically.
- The durable outbox is rebuildable from events and obligation IDs.
- One `(SessionId, CommandId)` binds exactly one verified principal, schema, and
  canonical command digest. An exact retry returns the recorded result; any
  mismatch is `IdempotencyConflict` and creates no semantic work.
- The first command binding/result commits atomically with its accepted
  event/outbox batch, so crash/retry cannot duplicate the command.
- The authoritative active-protocol projection has an exhaustive case and
  closure rule for every protocol variant.

### 17.2 Work invariants

- A `WorkRequest` is one durable logical need with origin, verification
  contract, and budget.
- A `WorkAttempt` is the sole durable identity of one try, references exactly
  one request, workflow continuation, context policy, and bounded allocation,
  and has one terminal outcome.
- A `WorkUnit` is only the ephemeral process/fiber executing an attempt and has
  no independent durable identity or ownership.
- A terminal work attempt cannot run again.
- Recording a terminal work outcome, changing the attempt from `Running`,
  consuming exactly one success/failure/cancellation continuation branch, and
  creating its obligations are one transaction.
- A tool schema or work kind confers no executable authority.
- Every workflow continuation contains explicit success, failure, and
  cancellation actions.
- Late outcomes identify their exact work/provider/effect attempt and
  transition-specific preconditions.

### 17.3 Continuation invariants

- Every running work attempt references one pending workflow continuation.
- A one-shot workflow continuation is applied at most once and records which
  success, failure, or cancellation branch consumed it.
- A suspended provider or workflow wait references a distinct await record,
  typed owner, target, and outcome it awaits; one work attempt has at most one
  waiting await record.
- Work-owned waits close only with their work attempt; workflow-owned waits
  close through response or their target's explicit cancellation action.
- The initial await algebra accepts only `WorkAttempt + ResumeProvider` or
  `WorkflowScope + ContinueAfterUser/ContinueAfterApproval` owner/target pairs.
- `AwaitTarget::ResumeProvider` names its prior provider turn and transcript;
  workflow user/approval waits instead name workflow actions and require no
  fabricated provider attempt.
- Applying a workflow continuation and its emitted transition batch commits
  atomically.
- A terminal `ToolRejected`, `ToolResolved`, `ApprovalDecided`, or
  `UserResponded` consumes only an await record with the matching type, target,
  and ID.
- When a terminal awaited outcome wins against a matching waiting await record,
  recording it, consuming the await record, and creating its next obligation
  commit atomically; if cancellation won, no task obligation is created.
- Effect state never appears in await-record state; an in-doubt effect leaves
  the matching await record waiting.
- Cancellation and completion/failure have one compare-and-swap winner over the
  same work attempt and continuation. The cancellation winner also cancels any
  owned waiting await record; late outcomes remain evidence only.
- Under the shared store/fair-delivery assumptions, a
  `ScopeCancellationRequested` record eventually delivers every durable
  `CancelWork`, `CancelAwait`, and `CancelFold` obligation, so no in-scope work,
  workflow-owned wait, or background fold remains live solely because
  cancellation delivery was lost.
- Replay reconstructs the same pending workflow continuations and await records.
- No durable control record depends solely on an unavailable provider
  conversation.

### 17.4 Context invariants

- A checkpoint terminates one protocol-closed contiguous segment of a named
  context lineage; it does not claim all causal consequences are complete.
- A fold covers exactly one immutable path segment
  `(retained_anchor, source_head]`, never an interval of the global event log.
- One parent-linked `ContextNode` topology defines both ancestry and order.
- A `FoldSource` records the lineage ID, retained anchor, exact ordered nodes,
  causal frontier, source head, and source digest.
- Segment kind, author, trust, schema, allowed provider roles, and provenance
  are covered by the domain-separated context-node hash.
- Bare artifacts cannot enter context without a typed segment reference, and
  the compiler rejects role placement that would promote untrusted data.
- Shared folds never absorb invocation-local suffixes unless an accepted event
  first appends their content to the shared lineage.
- The authoritative `ActiveProtocolProjection` includes every not-yet-closed
  work, continuation, provider, proposal, approval, authorization, await,
  effect, fold, join, cancellation, reservation, and reconciliation record,
  including terminal attempts with unapplied successors or unsettled exposure.
  A request receives only a deterministic, versioned
  `RelevantProtocolView`; prompt relevance never weakens reducer safety.
  The one exception is a multi-tool turn's not-yet-opened calls, which are held
  in the attempt's `pending-tools` field rather than as records and are
  therefore durable but not projected until each is opened (7.2).
- The relevant-view envelope is explicit even when it contains no active
  records; an absent protocol cannot be mistaken for an omitted current-state
  section.
- Pinned constraints remain an exact revisioned current-state view outside
  foldable history.
- A fold binds only pins covered by its source or selected by its recorded
  policy. An unrelated tail pin does not invalidate it; a covered pin change
  does.
- Fold activation verifies the source head remains on the active lineage and
  compare-and-swaps the active head under the compiler, pin policy, and covered
  pin digest.
- An out-of-order fold candidate is superseded; it cannot replace a newer head.
- Activation makes the summary a child of the retained anchor and rebuilds the
  exact descendant tail only when its recorded node/byte rebase bounds are
  satisfied. Exceeding a bound terminally supersedes the request without doing
  the rewrite.
- Rebased nodes preserve ordered segment references; pins retain stable
  event/artifact identities, and any pending fold that names replaced node IDs
  supersedes itself rather than following an implicit remap.
- Every fold request has exactly one terminal state: activated, rejected,
  failed, or superseded.
- Folding summary nodes uses the same transition and invariants as folding raw
  nodes.
- Raw events and source artifacts remain retrievable after folding.
- Pinned constraints survive folds according to policy.
- Derived summaries cannot create authority.
- A summary states that status is valid only as of its causal frontier; current
  unresolved state comes solely from the fresh active-protocol projection.
- Context compilation is deterministic for a fixed state and compiler version.

### 17.5 Cache invariants

- Cache metadata never affects semantic correctness.
- Token counts and cache telemetry attach to compiled requests, not context
  nodes.
- Every usage/cache measurement names its `ProviderAttemptId` and exact
  `PhysicalPrefixKey`.
- `PhysicalPrefixKey` contains only provider-visible scope, model/API identity,
  and exact serialized prefix hash. Logical memory head, compiler, and relevant
  protocol digest live in the separate `RequestPrefixAttribution`.
- Provider-reported hit telemetry is attributed to that attempt and physical
  key; `nom` does not claim to independently prove which internal provider
  cache entry served it.
- Unknown usage is represented as unknown.
- Volatile metadata does not alter a stable prefix.
- Tool-schema ordering is canonical.
- Logical semantic hashes and provider-serialized prefix hashes are both
  recorded and inspectable.
- The initial `ROOT`-anchored ordinary fold preserves only the immutable init
  prefix; subsequent anchored folds may preserve prior activated summary layers.
  A new summary is cold until provider observations say otherwise.

### 17.6 Tool invariants

- No built-in tool executes from an unvalidated proposal.
- Approval, authorization, `EffectPrepared`, and `EffectStarted` all bind the
  same domain-separated `ExecutionBinding` covering session/scope, tool/schema,
  canonical arguments, exact adapter implementation/deployment, effects,
  footprint, containment, preconditions, and policy.
- Authorization consumption and `EffectPrepared(execution_digest)` append are
  one atomic transition.
- A final binding mismatch, expiry, revocation, failed current precondition, or
  missing exact adapter produces `EffectAbortedBeforeStart(reason)` and no
  dispatch; the driver cannot substitute another adapter after
  `EffectStarted`.
- No external dispatch occurs before matching `EffectPrepared` and
  `EffectStarted` records are durable.
- Cancellation and start have one compare-and-swap winner for a prepared
  attempt; cancellation first yields `EffectAbortedBeforeStart`.
- Authorization cannot be reused when specified as single-use.
- Validation, containment, and effect state are recorded as separate facts.
- Containment is honestly classified as capability, sandbox, or opaque.
- An arbitrary shell is not structurally contained by a typed `Exec` record.
- Write preconditions are checked at execution time.
- A started effect without a durable observation is never treated as failure or
  automatically redispatched; recovery records `EffectInDoubt`.
- `EffectInDoubt` can advance only through a durable `EffectReconciled`
  transition.
- Each effect either has a safe reconciliation procedure or requires manual
  decision without automatic retry; a manual-only attempt may remain unresolved
  indefinitely.
- Conditional liveness under the shared store/fair-delivery assumptions: if the
  adapter returns, a watchdog supplies an indeterminate result, or recovery
  reacquires the session, a started effect eventually becomes observed or in
  doubt. Automatic progress is not claimed for a manual-only in-doubt effect.
- Secrets are redacted from display and ordinary persistence paths.

### 17.7 Provider invariants

- The canonical compiled request artifact and authorized cost reservation are
  durable before `ProviderStarted`.
- Every provider attempt has one work-turn or fold-generation consumer and a
  total next action for completed, failed, cancelled, and lost outcomes.
- Each terminal provider transition atomically records the terminal state,
  updates the exposure ledger, and creates exactly one durable
  `ApplyProviderNext` obligation.
- `ApplyProviderNext` either interprets a completed response, validates a fold,
  or terminally closes the owning work/fold. No terminal provider outcome
  leaves its owner running or pending without a next action.
- If owner cancellation wins before `ApplyProviderNext`, that obligation is
  consumed as suppressed late evidence and cannot interpret or reopen
  the owner.
- A started provider attempt without a durable response becomes
  `ProviderLost` on recovery and the same attempt is not silently redispatched.
- Every reservation assumes an uncached request and covers the maximum
  authorized input, output, and fixed charges; predicted cache warmth never
  discounts exposure.
- Missing or unknowable usage remains unknown and any lost-attempt exposure
  remains unsettled rather than being counted as zero.
- Unsettled exposure leaves the available budget only through billing-backed
  `ProviderChargeReconciled` or authenticated `ExposureReleased`.
- Conditional liveness under the shared store/fair-delivery assumptions: if the
  adapter returns a conclusive terminal outcome, a watchdog supplies a loss
  input, or recovery reacquires the session, a started provider attempt
  eventually becomes completed, failed, cancelled-after-start, or lost, and its
  recorded next action is eventually applied.

### 17.8 Resource invariants

- A newly reserved authorized maximum cannot exceed the remaining
  session, request, or attempt exposure limit without an explicit user
  decision.
- Actual externally reported cost may exceed an estimate or remain unknown; it
  is recorded visibly and never rewritten to preserve the budget invariant.
- Cancellation prevents new task-advancing dispatch in the cancelled scope but
  permits outcome recording, cleanup, and reconciliation.
- Output and artifact bounds are enforced outside model cooperation.

## 18. Testing strategy

### 18.1 Unit tests

Pure tests cover:

- authenticated command-envelope validation and command-ID deduplication;
- reducer transitions;
- atomic event/outbox obligation construction;
- workflow-continuation application and one-shot consumption;
- explicit workflow outcome branches;
- typed await-target matching, rejection paths, and one-shot consumption;
- safe-checkpoint selection;
- anchored fold-segment validation and activation compare-and-swap;
- covered-pin selection/digest validation and rebase-bound enforcement;
- context path selection;
- exhaustive active-protocol projection and deterministic relevant-view
  selection;
- context-segment role validation and exact pinned views;
- prefix canonicalization;
- effect-attempt lifecycle transitions;
- provider-attempt and exposure-ledger transitions;
- policy and footprint validation.

### 18.2 Property-based tests

Property tests should generate event sequences and assert properties such as:

```text
replay_is_deterministic
committed_transition_never_loses_required_obligation
active_protocol_projection_covers_every_unclosed_protocol
duplicate_command_id_is_idempotent
same_command_id_with_different_principal_conflicts
same_command_id_with_different_content_conflicts
workflow_continuation_applies_at_most_once
await_record_is_consumed_at_most_once
awaited_outcome_must_match_type_and_id
workflow_wait_needs_no_provider_owner
scope_cancellation_closes_owned_work
late_outcome_cannot_reopen_cancelled_work
denied_tool_resumes_with_rejection
observed_effect_consumes_only_matching_await
started_unobserved_effect_becomes_in_doubt
only_in_doubt_effect_can_be_reconciled
prepared_cancelled_effect_never_starts
changed_adapter_invalidates_approval
changed_containment_invalidates_approval
started_unobserved_provider_becomes_lost
every_provider_terminal_outcome_has_one_next_action
provider_retry_exhaustion_closes_work_or_fold
fold_never_loses_exact_descendant_tail
fold_covers_exactly_its_anchored_path_segment
fold_activation_requires_observed_active_head
unrelated_tail_pin_does_not_invalidate_fold
covered_pin_change_invalidates_fold
overlong_fold_rebase_is_superseded_without_rewrite
active_protocol_does_not_block_later_closed_segment
recursive_fold_preserves_transitive_coverage
canonical_prefix_hash_is_stable
same_prefix_bytes_in_different_scopes_have_distinct_attribution
reservation_assumes_cache_miss
untrusted_segment_cannot_compile_as_instruction
unauthorized_tool_never_executes
authorization_is_consumed_once
```

Generated invalid sequences should be rejected rather than reduced into
impossible state.

**This section is unimplemented.** There is no generator, no shrinker, and no
property runner in the suite. Every property above is instead asserted by a
hand-written check against a fixed scenario, and the difference is not
cosmetic. `workflow_continuation_applies_at_most_once` is a claim about all
interleavings; what is tested is one scripted race that was chosen because
someone already suspected it. A scripted test can only fail on the case its
author imagined, which makes this list a specification of intent and the suite
a set of regression anchors under it. The two are worth keeping distinct in the
reader's mind, because the properties *are* the theory: they are the statements
this design exists to make true, and none of them is currently falsifiable by
search.

Scripted coverage is nonetheless real where it matters most. The crash-window
tests (18.6, 18.7) drive genuine fault injection at committed boundaries rather
than simulating them, the architecture suite asserts structural properties over
the whole reducer, and the provider-conformance suite feeds raw bodies and
transport outcomes through the production interpreter. What is missing is
search: nothing in the suite tries an interleaving nobody thought of.

### 18.3 Model-based runtime tests

A small reference state machine can drive randomized commands, time advances,
provider completions, fold completions, cancellations, and crashes. The runtime
state is compared to the model after every transition.

**This section is unimplemented, and it is the harder of the two.** A reference
machine is only useful if it is meaningfully simpler than the implementation it
checks; a second copy of the reducer's logic tests nothing but transcription.
The tractable version models a projection rather than the state: entity counts
by kind and state, the one-waiting-await rule, obligation readiness, and the
budget partition into reserved/settled/unsettled. Those are cheap to compute
independently and are exactly where a randomized crash sequence would find a
discrepancy. That is the shape to build; none of it exists today.

### 18.4 Race and recovery tests

Tests should deliberately exercise:

- cancellation racing with workflow-continuation application;
- cancellation racing with provider-target and workflow-target await resumption;
- scope cancellation after an approval wait but before denial, followed by a
  late denial or effect result;
- cancellation racing with `EffectPrepared → EffectStarted`;
- fold completion racing with new messages;
- two fold candidates for the same predecessor completing out of order;
- fold completion racing separately with an unrelated tail pin, a covered pin
  addition/removal, pin-policy change, or compiler-version change;
- fold completion after the fresh tail exceeds each rebase bound, with an
  instrumented lineage store proving the reducer reads at most the bound plus
  one descendant before superseding;
- cancellation racing with tool authorization;
- a write proposal becoming stale before execution;
- an approved adapter implementation, deployment, or containment binding
  changing before effect start;
- provider completion after cancellation;
- every provider terminal branch followed by crash/redelivery of
  `ApplyProviderNext`;
- process death at each write boundary of the atomic command
  binding/result/event/outbox transaction;
- process death after an obligation commits but before it is delivered;
- a second process attempting to open the same session for writing;
- crash at every artifact publication and referencing-transaction boundary.

The optional parallel phase adds a separate test that two child completions race
to release one `All` join exactly once.

### 18.5 Provider contract tests

Each provider adapter should run a shared suite validating:

- stable serialization;
- exact request hashing and secret handling;
- tool-call decoding;
- streaming assembly;
- usage parsing;
- cache telemetry semantics;
- idempotency-key behavior where supported;
- cancellation behavior;
- completed, failed, cancelled, and lost outcome classification;
- secret redaction.

Live tests should be optional and clearly separated from deterministic tests.

### 18.6 Provider crash-window tests

Provider dispatch needs kill-and-replay tests:

- after canonical request/reservation preparation but before start;
- after `ProviderStarted` but before transport launch;
- after launch or remote completion but before response/usage commit;
- after `ProviderCompleted`, `ProviderFailed`, or confirmed cancellation but
  before `ApplyProviderNext`;
- after `ProviderLost` but before its terminal successor is applied.

A started unobserved attempt must become `ProviderLost`; it must not be charged
as zero, silently reused, or relaunched. Each completed, failed, cancelled, and
lost path must reach its recorded work or fold action. The fake provider should
simulate both idempotent and non-idempotent billing so the ledger exposes
possible duplicate cost, and late billing evidence must exercise
`ProviderChargeReconciled` and authenticated `ExposureReleased`.

### 18.7 Effect crash-window tests

The external-effect boundary needs explicit kill-and-replay tests at every
transition:

- before authorization consumption and `EffectPrepared`;
- after `EffectPrepared` but before starting;
- cancellation racing at `EffectPrepared`;
- after `EffectStarted` but before dispatch;
- after dispatch but before an observation is committed;
- after `EffectInDoubt` but before `EffectReconciled`;
- after await-record consumption but before later workflow progress.

For `EffectObserved`, `EffectReconciled`, and `ToolRejected`, fault injection
inside the reducer/store transaction must show all-or-nothing outcome recording,
await-record consumption, and next-obligation creation; there is intentionally
no externally visible state between those facts.

Recovery must never infer that an unobserved started effect failed. The test
suite should run the matrix against one safely reconcilable fake and one
manual-only fake.

### 18.8 Adversarial authority tests

The tool boundary should be tested against:

- `..` traversal;
- symlink escapes;
- absolute-path confusion;
- command argument injection;
- environment-variable leakage;
- oversized output;
- invalid Unicode and encoding;
- stale file hashes;
- duplicated attempt IDs;
- duplicated command IDs and cross-session command replay;
- an unauthorized principal granting approval;
- approval replay after proposal, footprint, precondition, policy, or deadline
  changes;
- approval replay after adapter implementation, deployment, or containment
  changes;
- untrusted artifacts placed in a system/developer provider role;
- prompt text attempting to grant itself authority.

Tests must assert the claimed containment. For example, an opaque
shell fake should demonstrate that a validated footprint is audit metadata, not
containment, while a capability-contained filesystem fake must be unable to
escape its supplied directory handle.

### 18.9 Artifact publication tests

The SQLite implementation fault-injects before and after event commit and
corrupts artifact bytes, length, MIME, digests, event bindings, and batch/input
bindings. Reopen and verification must reject every committed inconsistency; a
semantic artifact rejected at a provider boundary must not be published.

If a file-backed artifact store is introduced, its additional conformance
matrix must cover:

```text
temporary write
  → digest/length verification
  → file durability sync
  → atomic final-name installation
  → directory durability sync
  → referencing event/outbox transaction
```

After a crash at each boundary, replay may find no artifact or one fully
published unreferenced orphan. It must never find a committed required
`DurableArtifactId` whose bytes are absent, partial, or hash/length mismatched.
Reachability collection is not claimed until that algorithm and its active
control/provider/fold exclusions have executable tests.

### 18.10 Distribution tests

Distribution must be tested as product behavior rather than documented as a
manual installation recipe.

For every supported target:

- build the release artifact in CI;
- install it on a clean image or virtual machine without the language runtime;
- run `nom --version` and a headless self-test;
- perform HTTPS streaming against a controlled test server;
- spawn, cancel, and collect a child process;
- exercise Unicode and platform-specific paths;
- create, replay, and migrate a small session;
- verify that uninstall removes product-owned files without touching user
  projects;
- record compressed size, installed size, startup latency, and idle memory.

Package-manager installations should consume the same tested artifacts where
possible rather than rebuilding unrelated variants.

### 18.11 Fold-quality tests

Structural preservation is necessary but insufficient: a perfectly replayable
fold can still omit the fact that makes later work succeed. Maintain golden
conversation histories with explicit downstream probes. For each history,
compile both:

- a raw-history baseline view; and
- the folded view plus its exact fresh pinned and relevant-protocol views.

Run the same deterministic scripted probes over both. Check preservation of
user intent, decisions, unresolved questions, failed approaches, negative
evidence, repository facts, authority boundaries, and source citations.
Begin with a few histories containing corrections, failed approaches, and facts
that become important later. A fold candidate can be structurally valid yet
fail this semantic quality gate.

**This section is unimplemented.** No golden histories, downstream probes, or
raw-versus-folded comparison exist. Every fold test in the suite is structural:
coverage, digest, pin invalidation, rebase bounds, supersession, ordering. That
is the whole of what is verified about folding today, and section 10.3 states
the same limit from the theory side. Building this needs one thing the runtime
does not yet have (a way to compile a raw-history baseline view for a history
that has already been folded), so the gate is blocked on a mechanism, not
merely unwritten.

### 18.12 Causal integration tests

Do not hide every mechanism inside one giant "end-to-end" scenario. Use four
tests whose failures identify the broken dependency:

1. user → proposal → denial/rejection or bound approval →
   prepared/started effect → observation → verification → completion, with
   every successor represented by a durable obligation;
2. crash after effect start → replay → `EffectInDoubt` → reconciliation;
3. an anchored fold races with a fresh tail and covered/unrelated pin updates →
   terminal supersession/rejection or expected-head activation → exact tail,
   pinned-view, and relevant-protocol preservation, then the same operation
   recursively folds summary nodes;
4. after parallelism is added, two read-only branches → `All` join → one
   successor application.

## 19. Distinct failure modes

### 19.1 Hidden orchestrator

**Failure:** A dispatcher, router, policy component, or planning work unit
quietly becomes the only place that understands what happens next.

**Mitigation:** Only `reduce(state, input)` changes control state. Drivers use
fixed queue mechanics; adapters return outcomes. Plans, successors, and the
obligations needed to advance them are durable data committed atomically. Apply
the necessity rule before adding any new coordinator.

### 19.2 Cache dogmatism

**Failure:** Work receives irrelevant or correlated context solely to preserve a
cache hit.

**Mitigation:** Correctness is cache-independent. Compare verified outcome and
marginal cost against the serialized single-work baseline before adding another
context branch or parallel route.

### 19.3 Summary poisoning

**Failure:** An inaccurate, stale, or trust-promoting fold becomes a shared
false premise.

**Mitigation:** Fold only a protocol-closed anchored lineage segment; preserve
typed trust, raw sources, transitive provenance, the exhaustive active-protocol
projection, and exact pins; validate covered pins and compare-and-swap
activation within hard rebase bounds; keep the fresh tail exact.

### 19.4 Ambiguous or overstated effects

**Failure:** A crash causes unsafe retry, or a validated footprint is described
as containment when the executor is actually opaque.

**Mitigation:** Separate validation, containment, and effect state. Commit
preparation, durable dispatch obligation, and start before dispatch; preserve
`EffectInDoubt`; never automatically redeliver a started attempt; and allow only
safe reconciliation or an explicit manual decision.

### 19.5 Installation friction

**Failure:** An elegant backbone requires users to install Scheme, native
libraries, certificates, or a fragile package stack before `nom` can start.

**Mitigation:** Treat clean-machine artifacts and real HTTPS/SQLite/process tests
as an early gate. Reject the language choice if it cannot deliver a reliable
consumer installation.

## 20. Implemented dependency closure

The backbone is complete as one causal chain, not as a sequence of disposable
stages. The source boundaries correspond to dependencies that cannot be removed
without breaking the final effect:

1. **Canonical data and artifacts** provide stable IDs, hashes, checked boundary
   decoding, immutable domain values, and evidence references. Every higher
   layer depends on replaying the same meaning.
2. **SQLite commit and replay** atomically bind idempotent inputs, event batches,
   artifacts, and rebuildable obligations under one session writer. Durable CPS
   cannot survive a crash without this boundary.
3. **The pure reducer** owns every state transition for work, continuations,
   awaits, providers, effects, approvals, folds, joins, verification,
   cancellation, reservations, reconciliation, and atomic immutable
   configuration generations. Removing a case means the corresponding
   computation has no total durable next step.
4. **Context compilation** derives trusted roles, pins, relevant active
   protocols, canonical tool bundles, physical cache identity, byte-safe
   context bounds, and fold requests from replayed state. Provider adapters
   never own session memory.
5. **Provider execution and accounting** durably prepare exact bytes,
   pessimistically reserve exposure, commit start before launch, collect typed
   terminal evidence, recompute cost, and apply one successor. Both scripted
   and OpenAI-compatible adapters use this path.
6. **Tool authority** parses proposals into closed schemas, decides policy,
   binds approvals to exact execution identity, consumes authorization once,
   starts before launch, and records observed or in-doubt receipts. Tool code
   cannot resume workflows directly.
7. **Cell topology** partitions one existing allocation among typed child work
   and synthesis, records exact `All` membership, and releases one continuation.
   It adds specialized computation without creating another identity or budget.
8. **The runtime and client** fairly drive obligations, signal live
   cancellation, recover uncertain starts, execute verification, and expose
   commands plus chat/work/context/cost projections. The CLI and TUI are
   clients of the same boundary.

The complete suite exercises these pieces both independently and together,
including a real SQLite store, temporary repositories, local HTTP transport,
subprocess cancellation, ordinary folds, summary-over-summary gigafolds,
static and provider-proposed cell division, approvals, cost overruns, crash
recovery, and a packaged command-line run.

The Ratatui client is the first product surface over these semantic inputs. It
is not persistence, authority, memory, or a coordination layer. Its left chat
pane projects user/model messages, questions, steering, and reactions; its work
pane projects typed events, effects, cells, verification, cache, and cost
without either pane owning runtime state. A single versioned snapshot command
reads all of those projections from one replayed head. The client retains one
line-oriented Scheme session process while it is open. Prompts, steering,
cancellation, snapshots, and asynchronous completions therefore enter one
runtime and one session writer; they are not competing CLI processes with
different in-memory heads. An advisory database-file lease rejects another
mutating process while that session runtime is alive.

## 21. Remaining evidence and product measurements

The unresolved questions are measurements or explicit platform features, not
placeholders inside the current architecture:

- Build and exercise consumer artifacts on each intended Linux and macOS
  architecture, recording dynamic libraries, Unicode-path behavior, HTTPS,
  SQLite locking, process groups, cancellation, startup, and relocation. Add a
  Windows authority adapter only with equivalent tests; Chez platform support
  alone is not evidence.
- Exercise opt-in paid providers to compare their reported cache read/write
  telemetry against the exact stored physical prefix identities and billing.
  Provider internals remain untrusted even after observation.
- Benchmark representative coding tasks before adding learned routing.
  Deterministic static splitting and “do not split” already exist; a smarter
  policy must improve verified outcome per cost or latency.
- Select and verify OS sandbox/capability mechanisms per target if stronger
  containment is a release requirement. Path checks and declared network intent
  must not be renamed as sandboxing.
- Extend the current 10,000-entity append/integrity/cold-replay baseline with
  representative long coding histories before adding SQLite snapshots,
  external blob storage, retention, or secondary indexes. Each optimization
  must preserve replay and raw fold provenance.
- Test the two-pane chat/work projection with users. Reaction rendering,
  streaming presentation, and terminal ergonomics belong to that client, while
  durable reaction metadata, commands, approvals, cancellation, and semantic
  events remain in the backbone.

## 22. Design litmus tests

Future proposals should be tested against a few concise questions:

1. **What concrete failure appears if this component is removed?**
   If none can be demonstrated, it is not backbone machinery.
2. **Would this still work after every provider cache is evicted?**
   If not, cache has become correctness state.
3. **Can the result be reconstructed without one model's private history?**
   If not, a hidden cognitive manager has appeared.
4. **Can the runtime say exactly what a suspended computation awaits?**
   If not, its continuation is hidden in an ephemeral model context.
5. **Can the user trace an effect to intent, authorization, attempt, and
   observed, in-doubt, or reconciled outcome?**
   If not, authority is opaque.
6. **Can a reviewer inspect raw evidence behind a recursively folded summary?**
   If not, folding has become destructive.
7. **Can the core behavior be tested without a UI or live model?**
   If not, the backbone is not sufficiently separated.

## Conclusion

The core idea is not a swarm, a biological simulation, or a large agent with
helpers. It is one durable coding-assistant identity implemented as a set of
replaceable, bounded work executions over shared authoritative state and
explicit durable continuations.

The event log preserves truth, and its durable obligation projection preserves
what must happen next. Artifacts preserve evidence. The context lineage plus
the exact current pinned and request-relevant protocol views construct the
environments in which continuations resume. Onion folding replaces
protocol-closed anchored segments without destroying raw history or blocking
current work; gigafolding is simply the same fold applied recursively to summary
nodes. Prompt caching makes structurally shared environments economical but
remains disposable. Defunctionalized continuation records preserve control flow
across provider calls, effects, user input, and crashes. One pure reducer owns
authoritative transitions; pure helpers compile context and decide policy,
while asynchronous narrow adapters invoke providers and execute started effects
without becoming orchestrators. Typed command principals, context roles,
validation, policy, containment, durable attempt state, and bounded cost
reservations ensure that model proposals gain effects only through explicit
authority.

With these boundaries, the UI (including the shipped Ratatui client) remains a
consumer rather than an architectural dependency: the chat view presents the
one coherent relationship, and the work view presents the inspectable activity
that sustains it.
