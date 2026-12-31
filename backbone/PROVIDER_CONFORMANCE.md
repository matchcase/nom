# Provider conformance

## 1. Purpose

This document defines the boundary where provider-controlled bytes become
`nom` domain values. It is narrower than a promise to support anything marketed
as “OpenAI-compatible.” A route names an exact API protocol, and the adapter may
assume only what that protocol states here.

The categories are normative:

- **Require**: absence or invalid shape makes the response malformed.
- **Tolerate**: observed deviations are accepted without weakening tool,
  accounting, or continuation invariants.
- **Refuse**: the response becomes explicit failed evidence; no effect begins.
- **Unknown**: the response may continue semantically, but its charge remains
  unsettled until reconciled.

The raw response artifact is durable whenever bytes were received within the
configured transport bound. Provider output never mutates session state
directly. The adapter returns one typed terminal value, and the reducer decides
its continuation.

## 2. Evidence

The `openai-chat-v1` contract is grounded in:

- the official [OpenAI Chat Completions API
  reference](https://platform.openai.com/docs/api-reference/chat/create),
  which defines message content, function tool calls,
  `parallel_tool_calls`, and `prompt_tokens_details.cached_tokens`;
- the official [DeepSeek Chat Completion
  reference](https://api-docs.deepseek.com/api/create-chat-completion), which
  explicitly warns that generated function arguments may be invalid and
  defines `prompt_cache_hit_tokens + prompt_cache_miss_tokens =
  prompt_tokens`;
- the official [DeepSeek context-cache
  guide](https://api-docs.deepseek.com/guides/kv_cache), which identifies hits
  and misses as the two input cache classes;
- the live observations recorded in `NOTES_FROM_A_VISITOR.md`: DeepSeek
  returned multiple calls despite `parallel_tool_calls: false`, a weaker model
  omitted required write arguments, and the endpoint emitted both cached-token
  and hit/miss telemetry;
- a live [OpenCode Go](https://opencode.ai/docs/go/) GLM-5.2 check on
  2026-07-28. Across two isolated runs, the endpoint alternated between exact
  `prompt_tokens_details.cached_tokens` and null/absent cache details, returned
  one transient HTTP 500, and then completed the same task on a clean retry.
  The successful run crossed four provider turns, approval, typed write,
  receipt, and final answer; produced a 6,091-byte `konnichiwa.html`; and passed
  store verification.

An observed deviation enters this contract only when accepting it preserves
the same authority and accounting guarantees. Otherwise it remains a refused
case even if a popular model emits it.

## 3. Pinned protocol and transport

### 3.1 Route binding

**Require**

- The durable route API format is exactly `openai-chat-v1`.
- The live adapter identity exactly matches the route and prepared attempt:
  provider ID, implementation, deployment, and configuration digest.
- The response status is an integer HTTP status and the body is a bytevector.
- The complete body fits the adapter's configured response maximum.

The live implementation accepts HTTPS endpoints and loopback HTTP endpoints.
Credentials are launch-only and are represented in adapter identity by a
one-way credential scope, never by persisted secret bytes.

### 3.2 Request

`nom` emits a non-streaming Chat Completions request with:

- exact model and output limit from the pinned route;
- canonical system/user/assistant message ordering;
- a closed built-in tool bundle plus `nom_answer`, `nom_question`, and
  `nom_delegate` (or only `nom_fold` for fold generation);
- `tool_choice: "auto"`;
- `parallel_tool_calls: false`;
- strict JSON Schemas with `additionalProperties: false`.

The context is a canonical semantic projection, not a replay of a provider's
private transcript. Resolved effects return as bounded user-role receipt
messages. Therefore `nom` does not depend on a provider retaining a private
conversation ID or accepting provider-native tool-result continuation state.

## 4. Successful response envelope

### 4.1 Common envelope

**Require**

- A 2xx body is one complete UTF-8 JSON value.
- The root is an object with a nonempty `choices` array.
- The first choice has a `message` object.
- The message contains either a nonempty `tool_calls` array or string
  `content`.

Only the first choice is authoritative. Additional choices are ignored.

**Refuse**

- truncated JSON, invalid UTF-8/JSON, empty choices, missing message;
- a message with neither calls nor string content;
- an unknown tool name;
- a bounded semantic artifact whose UTF-8 bytes exceed its route limit.

Malformed 2xx bytes are recorded, the provider attempt fails, and usage is
unknown.

### 4.2 Text answer

A string `content` with no tool calls becomes one bounded assistant answer.
When calls are present, calls own the turn and incidental content is ignored.

### 4.3 Tool calls

**Require for every call**

- a `function` object;
- string `function.name`;
- string `function.arguments` containing one complete JSON object;
- every authority-bearing argument required by the selected tool schema.

The provider's `tool_call.id` and `type` fields are opaque and are not trusted
as domain identity. `nom` derives proposal IDs from the durable provider attempt,
raw response digest, and (when there are multiple calls) the call index.

**Tolerate**

- one or many calls even though the request disabled parallel calls;
- repeated or missing provider-native call IDs;
- extra JSON argument members that have no mapping into the closed internal
  tool schema.

Multiple calls are validated as one batch and then drained in response order
through the existing one-await effect dispatcher. All future proposal and await
IDs are reserved before the first effect can begin. This is sequential
execution bought with one provider prefix, not concurrent authority.

**Refuse**

- malformed JSON arguments;
- missing `expected`, `max_bytes`, or any other required authority field;
- arguments that fail the internal typed validator;
- duplicate or colliding internal proposal/await IDs;
- a multi-call turn containing `nom_answer`, `nom_question`, `nom_delegate`,
  or `nom_fold`. Those control operations own a whole turn.

Planned write/patch artifacts are published only after every call in the
response validates. A refused call or batch cannot smuggle omitted, oversized,
or valid-before-invalid sibling content into the artifact store.

## 5. Usage and local pricing

The route's immutable price snapshot is the authority. Provider-reported money
is never trusted; `nom` recomputes integer microdollar cost.

### 5.1 Authoritative fields

For `openai-chat-v1`:

- total input: `usage.prompt_tokens`;
- output: `usage.completion_tokens`;
- cache read: `usage.prompt_tokens_details.cached_tokens`;
- compatible cache-read evidence:
  `usage.prompt_cache_hit_tokens`;
- compatible uncached evidence:
  `usage.prompt_cache_miss_tokens`;
- cache write: exactly zero.

DeepSeek hit plus miss must equal prompt tokens. When both OpenAI cached-token
and DeepSeek hit/miss fields are present, every derivation must agree.
`total_tokens` is redundant and is not an accounting authority.
Anthropic's `cache_creation_input_tokens` is a foreign extension and has no
meaning under this protocol.

### 5.2 Settlement

**Settle**

- all nonzero-priced counts are known nonnegative integers;
- cache read does not exceed input;
- redundant cache evidence agrees;
- locally recomputed cost is valid.

**Unknown**

- the usage object is absent;
- a nonzero-priced count is absent or invalid;
- usage is partial, including null cache details at a nonzero cache-read rate;
- redundant fields contradict;
- a terminal transport/provider failure has no trustworthy billing report.

An absent count may normalize to zero only when its stored rate is zero.
Unknown exposure becomes an unsettled reservation and is removed from the
remaining authorized budget. Later work can spend only genuinely remaining
authority; it cannot reuse the held amount. The reservation is never released
because a field was omitted.

## 6. Failure, cancellation, and bounds

| Observation | Typed result | Charge |
| --- | --- | --- |
| 2xx malformed or truncated body | failed malformed-provider-response with raw artifact | unknown |
| 429 or other non-2xx status | failed http-status with raw artifact | unknown |
| 5xx status | failed http-status with raw artifact | unknown |
| disconnect/libcurl failure | failed adapter-error | unknown |
| response exceeds configured bytes | failed adapter-error; oversized body is not published | unknown |
| cancellation observed by transport/delay | cancelled transport/adversarial delay | unknown unless exact usage exists |
| crash/lost after durable start | recovery records lost | unsettled until reconciliation |

Ordinary work attempts are single-shot and are not silently retried. Fold
generation has its separately bounded durable retry continuation.

## 7. Executable adversarial double

`make-adversarial-openai-provider-adapter` is a first-class Scheme adapter. It
uses the same response interpreter as the live HTTP adapter and runs on the
normal runtime worker path.

Its canonical scenario grammar is:

```scheme
(http DELAY_MS STATUS LATENCY_MS BODY-STRING)
(transport-error DELAY_MS MESSAGE)
(for PROVIDER-ID SCENARIO)
```

The body string is fed to the production JSON/tool/usage interpreter. Delay is
real wall-clock delay checked for cancellation every ten milliseconds.
`for` binds a scenario to an exact provider attempt so cellular or fold tests
do not depend on thread scheduling.

`scheme/provider-conformance-tests.ss` covers:

- a live operation surviving an immediate wait and observing cancellation;
- OpenAI, DeepSeek, and observed GLM usage dialects;
- absent, partial, and contradictory usage;
- multiple tool calls with repeated vendor IDs;
- omitted authority-bearing tool arguments;
- atomic refusal of a batch with valid planned content before a malformed call;
- truncated and oversized bodies;
- 429 and 500 statuses;
- transport disconnects.

The socket-based Ruby fixture remains only for libcurl integration: headers,
real response streaming/bounds, cancellation callbacks, and loopback transport.
New semantic compatibility cases belong in the Scheme conformance suite rather
than as another hand-written HTTP route.

## 8. Unsupported protocols

The following require separate pinned contracts and adapters:

- OpenAI Responses API;
- streaming/SSE Chat Completions;
- Anthropic Messages and prompt-cache creation pricing;
- provider-managed conversation state;
- image/audio/realtime message variants;
- a vendor dialect whose billable classes cannot be represented by the stored
  route pricing.

Unsupported fields are either ignored when semantically inert or fail closed
when they affect authority, context bounds, continuation ownership, or cost.
They never silently redefine `openai-chat-v1`.
