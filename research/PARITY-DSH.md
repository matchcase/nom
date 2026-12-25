# Parity with DeepSeek Harness: what is actually missing

Scope: the **engine**. UI, editor integration, and consumer surface are out
by decision — nom is a development harness first, with a consumer harness
derived from it later. What follows is measured against the dsh checkout at
`/tmp/opencode/reference/deepseek-harness` (50 packages under `packages/`,
its `docs/architecture.md`, and its generated `docs/tool-catalog.md`).

Read this before claiming parity in any direction. Both harnesses are ahead
of the other in places, and the places are not symmetric.

## Where nom is already ahead

Not flattery — these are things dsh does not have, and they are the reason
nom exists.

| | nom | dsh |
|---|---|---|
| Store | Event-sourced, replay-verified: `verify-store` reproduces state from the log and is checked in CI | Append-only `SessionEvent` log with a runtime invariant that model-visible input is logged; no replay verification |
| Authority | proposal → approval → authorization → execution-digest → single-use consumption, each a durable entity | `ctx.guard` approval policy over a tool pipeline |
| Budget | Structural: reservations settled against a session ceiling, refused before the call | Telemetry and limits, not a refusal gate |
| Effects | Typed receipts carrying footprint, before/after, usage, reconciliation class | `tool/result` events |
| Crash recovery | `in-doubt` effects reconciled after SIGKILL; the durability suite kills 8 mid-flight and verifies all 8 | Session resume from the log |
| Vocabularies | Closed, with published horizons and cardinality tripwires that fail the build when a symbol is added | Open plugin registries |
| Concurrency | Thread per operation with cancel tokens and a completion queue | Single-threaded event loop |

The last row matters for the gaps below: nom already has the machinery a
background job needs. It is not exposed to the model, which is a different
and much smaller problem than not having it.

## Where dsh is ahead — the real gaps

Ranked by what would actually block nom on a real repository.

### 1. Background execution and job control — MISSING

dsh: `bash(run_in_background: true)` registers with `ctx.jobs`; `job_list`,
`job_output`, `job_kill` collect it. PTY sends and subagents register with
the same kind-agnostic controller.

nom: `run-process` is await-and-block with a timeout up to 600s and bounded
output. A model that starts a test suite waits for it and can do nothing
else; a dev server cannot be started at all.

The runtime already forks a thread per operation with a cancel token and a
live registry (`spawn-operation!`). What is missing is the model-facing
verb and the durable entity to collect a result later.

**Assessment: the largest true engine gap. Tractable — the machinery exists.**

### 2. Task list (`todo_write`) — MISSING

dsh: session-owned todo state, written by the model, rendered by UIs.

nom: nothing. A multi-step task holds its plan in the prompt, where a fold
can compact it away.

Cheap, and it is not cosmetic: an explicit externalised task list is one of
the few prompt-level mechanisms with a measurable effect on multi-step
completion. It also fits nom's grain exactly — a typed entity with a
horizon, surviving folds because it is state and not history.

### 3. Web access (`web_fetch`, `web_search`) — MISSING

nom cannot read a document. For real tasks — an API's docs, an error
message's upstream issue — this is load-bearing. `web_fetch` is tractable
(curl is already linked); `web_search` needs a provider.

### 4. LSP — MISSING

dsh keeps language servers behind `ctx.lsp` with a stable model-visible
schema and a structured `LSP_UNAVAILABLE` when no provider is mounted.
Real-repo navigation (definitions, references, diagnostics) is grep-only in
nom. Large, and worth doing after a real-repo benchmark shows what it costs
to be without it.

### 5. MCP — MISSING

The extensibility surface everything else in the ecosystem speaks. Large.

### 6. Streaming — MISSING

dsh: `llm/stream` → `assistant/chunk*` → `assistant/message`, with raw
chunks kept for replay fidelity.

nom: one provider attempt produces one durable outcome. For a headless
harness the UX argument is weak, but two engine arguments are not: cancelling
a doomed generation early, and time-to-first-token as a measurable. It also
interacts with nom's durability model in a way that needs design, not just
code — a chunk is model-visible, so by nom's own rules it must be in the log.

### 7. Attachments and images — MISSING

`read_image` plus a route that declares image input. Needed for any task
whose input is a screenshot. Out of the current bench's scope.

### 8. Persistent shell / PTY — MISSING

Distinct from (1): a shell whose state survives between calls. Lower value
once background jobs exist.

### 9. Skills, plan mode, goals, schedules, workflows, agent teams — MISSING

dsh ships all of these as plugins. Each is a prompt-and-state mechanism
rather than a new capability. `plan mode` and `skills` are the two with
evidence behind them; the rest are composition conveniences.

## Where the difference is a design choice, not a gap

**The plugin architecture.** dsh is "everything is a plugin" on Cordis:
model adapters, the tool registry, the session log, and the agent loop
itself are replaceable from configuration. nom is a monolith with closed
vocabularies, published horizons, and cardinality tripwires that fail the
build when a symbol is added.

These are opposite bets, and adopting Cordis's would delete nom's. A closed
vocabulary is what lets nom say what it made inexpressible; an open registry
cannot make that claim about anything. Chasing plugin parity would be
copying the rival's differentiator at the cost of nom's own.

What is worth taking from dsh here is narrower and real: the **seam**
discipline — a capability is a service definition, a provider, and a
consumer, and one provider swap moves everything built on it. nom already
does this for oracles (`make-*-provider-adapter` behind one state machine)
and for containment. It does not do it for the filesystem or for
subprocesses, which is why a remote sandbox is not reachable by swapping one
thing.

## Honest verdict on "parity"

Not achievable in one session, and the word needs splitting:

- **Kernel parity: nom is ahead** and has been for a while. Durability,
  authority, budget, recovery, replay.
- **Capability parity: nom is behind by roughly items 1-8**, of which 1-3
  are the ones that block real work.
- **Architectural parity: not a goal.** Deliberately different bet.

The path to a defensible claim is: close 1-3, then run a real-repository
benchmark (rung 2), because the remaining gaps should be prioritised by what
that benchmark actually charges for rather than by this list's guesses.

## Scoping result: both top gaps need the same two seams

Gaps 1 and 2 were scoped against the code rather than estimated. Neither is
blocked where it looked blocked, and both need the same two things.

**Seam A — "record something and continue the turn" — EXISTS.** The initial
read said it did not: every model action is either an effect (asynchronous,
awaited) or a turn-ender, with nothing in between. That is wrong.
`work-correction-transition` (reducer.sls) already does exactly this. It
consumes the obligation, creates the next provider attempt for the same
work, and carries a note into the compiled request as an invocation-local
continuation entry — today `((rejected-response ,reason))`. A task-list
write, or a background job's "started, id X", is that same transition with
a different note and an extra created entity. `next-correction-provider-id`
also supplies the bound a model writing task lists in a loop needs.

**Seam B — model-authored state reaching the prompt — does NOT exist.** A
durable fact only reaches the model if it is in the compiled prompt, and the
prompt is assembled from `context-spec`, a versioned 12-element structure.
Pins occupy index 5 and are the only state-not-history channel; they are why
a pinned constraint survives a fold. A task list needs the same treatment,
which means a thirteenth element and a `context-compiler-version` bump.

The bump is the real cost and it is not hidden: the compiler version is part
of the physical prefix key, so every session's cache-read drops once on the
first request after it changes. That is acceptable and should be paid
deliberately, in a pass that owns it, rather than bolted onto a feature.

The entity work itself is small and the vocabulary machinery works as
designed: adding `todo-list` to `entity-schemas` immediately failed
`entity-kind-cardinality` at 28-versus-27, and then failed
`every-kind-is-classified` until the A10.1 audit was told which class the
new kind belongs to. Two tripwires, both firing on a genuinely new symbol,
before a single line of behaviour existed.

## Build order

1. **Seam B first, on its own**: a thirteenth `context-spec` element for
   model-authored session state, the version bump, and the prefix-key
   consequence measured rather than assumed.
2. **Task list** (gap 2) on top of it: `todo-list` entity, `nom_todo`
   control tool beside `nom_answer`/`nom_question`/`nom_delegate`, gate
   case, `apply-todo` modelled on `work-correction-transition`.
3. **Background execution** (gap 1): the same shape, plus a `job` entity and
   the three collector tools. The runtime already forks a thread per
   operation with a cancel token, so the execution half exists; what is new
   is the durable handle and the model-facing verbs.
4. **`web_fetch`** (gap 3): independent of both seams — an ordinary effect
   with an empty workspace footprint. The smallest of the four.

Each lands with behavioural tests, a break-test, and an updated vocabulary
horizon — adding a tool symbol is supposed to fail the build until the
horizon is restated, and that is the mechanism working, not an obstacle.
