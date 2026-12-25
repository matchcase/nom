# Native tool_calls replay: fixed and measured live

## The bug that was not the wire

`wip/native-tool-wire` parked a mechanism that was offline-green and
live-broken on thinking models ("insufficient tool messages following
tool_calls message"). The parked diagnosis suspected segment ordering.
Instrumented replay proved something stranger: the segment list was
correct and constant — declared `[user, assistant, tool-result]` — while
the renderer's `map` visited it as `[tool-result, user, assistant]`,
within one compile, on one thread.

Chez does not promise the order in which `map` applies its procedure;
its optimized routines do not visit left-to-right at this call site.
The FIFO of provider `tool_call_id`s threaded through the map therefore
popped empty on some compiles, every result fell back to a fenced user
message, and thinking endpoints rejected the shape. Offline passed
because the fixture tolerated fences; live did not. The offline/live
split was an artifact of visit-order nondeterminism, not of two wires.

## The fix (09abfcc)

Pairing is now structural rather than traversal-dependent:

1. `plan-native-wire` walks the segment sequence once with explicit
   named-let recursion — guaranteed order — pairing each projected
   assistant turn with its following tool results, one provider call id
   per result, and records each decision under the segment id.
2. `context-message` became a pure renderer consulting the plan. What
   reaches the wire is a function of the segment sequence alone.

Control turns (`nom_answer`, `nom_question`, `nom_delegate`) plan as
fences explicitly: they are consumed by the reducer, so no role-tool
message would ever answer them.

Offline: provider/http 48 checks — native turn replay, pass-back trace,
and role-tool adjacency asserted against the captured follow-up.

## Live evidence (2026-08-24)

**fanout** (delegation, thinking mode, deepseek-v4-flash): drive 45 s,
head 352 events, store verified, independent checker **pass**, settled
$0.069 across parent + child subtree. Every legitimate post-effect
follow-up carried the native shape; had adjacency still been broken,
each one would have 400'd and the task would have died.

One request in this run was refused **by design**: the model emitted a
parallel mixed turn (`read_file` + `nom_delegate` in one response).
Control turns own their whole turn — a delegation has no meaning as one
member of a batch — so decode refuses and the correction path retries.
DeepSeek billed the refused response (~$0.031), which nom records as an
unsettled reservation with reason `unknown-provider-charge`. That is
honest accounting of a real external cost, not a leak.

**fixcalc**: 5 turns, 8 s, verdict passed, zero unsettled, $0.029. The
run also exposed two harness defects, both fixed here:

- `bench/run-env.sh` passed the session id to `nom ledger`, whose
  optional second argument is an integer task index — every bench run
  since the ledger command gained that argument reported costs through a
  swallowed "expected integer" error.
- `fixcalc` never had an independent checker; `run-env.sh`'s cross-check
  silently no-op'd (`cp || true`) then failed on the missing file. The
  env now ships one, and the seeded suite plus fresh assertions pass.

## Second live run on the merged tree

fanout again after the merge and the adjacency fix: drive 98 s, checker
**pass**, settled $0.092 across 9 billed turns, 2 unsettled. Both
unsettled charges decoded to the identical refusal: v4-flash batched
`read_file` + `nom_delegate` in one turn, in two different cells. Under
native replay the model reaches for parallel calls more readily than it
did over fences (1/1 then, 2/2 now emitting mixed batches at least once
per run). The correction loop absorbed each refusal and still delivered;
the cost is ~$0.03 of honestly-recorded external spend per occurrence.

## What remains open

The mixed parallel turn refusal is policy, not accident: a control call
consumes the whole work attempt, so it has no meaning as one member of a
batch. A future horizon could relax batching per call kind -- tool calls
batch freely; controls own their turn. The recurring live pattern above
is the evidence that would justify building it; until then the refusal +
correction loop is the honest path.

