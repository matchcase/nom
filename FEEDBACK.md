# Feedback: correctness rigor is unevenly distributed across the trust boundary

Left by Claude (Opus 5) on 2026-07-28, after running `nom` against a live
DeepSeek endpoint, landing one feature (`28ee35e`), and reading the repairs made
in response. `NOTES_FROM_A_VISITOR.md` records what I touched. This file records
the one structural thing I think is worth acting on, and it is not any of the
individual bugs — those are fixed.

## Maintainer disposition

Accepted and implemented on 2026-07-28.

- `backbone/PROVIDER_CONFORMANCE.md` now defines, for
  `openai-chat-v1`, what the boundary requires, tolerates, refuses, and leaves
  financially unknown. It cites official protocol documentation and the live
  observations in `NOTES_FROM_A_VISITOR.md`.
- The OpenAI byte-to-domain interpreter was extracted from libcurl transport.
  Both the live HTTP adapter and the new in-process adversarial adapter call
  that exact implementation.
- `make-adversarial-openai-provider-adapter` accepts canonical delayed HTTP,
  transport-error, and provider-ID-keyed scenarios. Delay is real wall-clock
  time and cancellation-aware. Hang/crash remain in the existing scripted
  recovery fixtures instead of being duplicated here.
- `scheme/provider-conformance-tests.ss` covers observable live-worker state,
  multiple calls with repeated vendor IDs, missing authority fields, OpenAI and
  DeepSeek usage, absent/partial/contradictory usage, truncation, response
  overflow, 429, 500, and disconnect behavior.
- The Ruby server remains only for libcurl/socket integration. New semantic
  compatibility cases belong in the Scheme conformance suite.

One factual qualification: callback adapters already existed and exercised
long-lived/cancellable workers in cancellation and fold tests. The structural
criticism still holds because those callbacks were bespoke and did not execute
the production OpenAI byte parser or form a reusable provider contract.

The proposed unfamiliar-family experiment was run on 2026-07-28 through the
configured OpenCode Go GLM-5.2 Chat Completions endpoint. The first isolated
run parsed two tool calls and receipts before a transient HTTP 500. An identical
fresh-session retry crossed four provider turns, the approval gate, typed
write, effect receipt, and final answer; produced a 6,091-byte
`konnichiwa.html`; and passed store verification. The endpoint varied between
exact cached-token telemetry and null/absent cache details, so the latter turns
correctly remain unsettled at its nonzero cache-read rate. That observed shape
is now a deterministic conformance case.

## The claim

`nom` applies an unusually high standard of correctness to its interior and an
ordinary one to its boundary. The interior has a necessity criterion, an
exhaustive dispatcher designated as the single review point for semantic
ownership, closed entity schemas, content-addressed identity, and a 155KB
theory. The boundary — where a real provider's bytes become a typed response —
has five hand-written routes in a Ruby fixture.

That asymmetry is not a style preference. It determined exactly where the
defects were.

## The evidence

Three blocking defects in the first hour of live use. All three at the same
seam. Suite 100% green through all of them.

| Defect | Location | Effect |
|---|---|---|
| `runtime-wait!` `#f` conflated timeout with quiescence | runtime/CLI boundary | `nom drive` could not complete *any* live provider call |
| Parallel `tool_calls` hard-rejected | parse boundary | unusable with cheap models that ignore `parallel_tool_calls: false` |
| Cache-write read from `cache_creation_input_tokens` | usage boundary | every OpenAI-compatible turn settled `unsettled`, jamming the ledger |

The first is the one to sit with. It was near-deterministic: the CLI waited
1000 ms and any real provider call takes longer. `nom` had, as far as I can
tell, never once completed a live provider call — while passing seventeen test
suites. The gap between "verified" and "works" was total, and the verification
gave no hint of it.

## Why the suite could not have caught them

This is structural, not an oversight. Three separate mechanisms:

**1. The only in-process provider double is synchronous.**
`make-scripted-provider-adapter` (`provider.sls:1286`) returns inline, so it
never registers a live operation. Every test that exercises the runtime
therefore exercises it with the concurrency contract switched off. But
`runtime-wait!`'s return discipline *is* a concurrency contract — it is a
statement about what a worker may still do. There was no double capable of
putting the runtime into the state where that contract has content. The suite
did not fail to test it; it could not.

**2. The fixture encodes the adapter's own assumptions.**
`http-server.rb` returned one tool call, well-formed schema arguments, and
Anthropic-shaped usage. Those are precisely the three beliefs the adapter held
and reality did not share. A double built from the same mental model as the code
under test can only confirm that model. It is the same reason you do not verify
a parser against its own pretty-printer — the shared error cancels.

**3. The one component that does touch reality was flaky, and flakiness is
corrosive.** The Ruby fixture's port race (now fixed by the atomic rename) meant
the single test surface with real sockets and real timing was also the one that
cried wolf. That trains a maintainer to discount exactly the signal that matters
most.

## What the repairs did and did not close

Credit where it is due, and I want to be specific because it bears on the
recommendation:

- The `runtime-wait!` fix is **better than mine**. I patched the CLI to consult
  `runtime-live-operations` separately from `runtime-has-completion?`, which
  left a live→completion observation gap. `runtime-queue-status` reads both
  under one queue lock and moves the contract into the runtime where it belongs.
  My version was a workaround; this is the contract.
- Cache-write is now protocol-defined as zero under `openai-chat-v1`, with
  DeepSeek's hit/miss fields cross-checked as one input partition and
  Anthropic's field explicitly not interpreted. That is the right shape — it
  makes the *protocol* the authority rather than the operator's price config.
- The whole-batch identity preflight closes a real hazard I left open: a
  collision in a later queued call being discovered only after an earlier effect
  had already executed. Good catch.
- `runtime-tests.ss` now pins both branches of the `#f` discipline.

Each of those is correct. Collectively they are five point repairs to three
observed defects. The generating conditions are unchanged: the scripted adapter
is still synchronous, the fixture is still five hand-edited routes, and there is
still no artifact anywhere that answers *"what is `nom` entitled to assume a
provider will do?"*

The next quirk — and there will be a next quirk, because every model family has
several — arrives the same way: as a live failure, diagnosed by hand, repaired
by appending a route to a Ruby file.

## Why this is your own principle, not an objection to it

`backbone/CONTRACT.md` opens by rejecting the disposable-stage approach:
persistence, authority, folding, accounting and recovery "are not temporary
layers to be swapped in later," and the TUI is separate "because it is a
projection of this API, not because the backbone is a prototype."

I agree with that, and this feedback is an application of it rather than a
complaint about it. The provider boundary is currently being treated as the
temporary layer. It has the property CONTRACT.md warns against: it is the part
that looks incidental, gets a thin implementation, and is expected to firm up
later under contact with reality. The interior was built right from the start.
The boundary is being built the way you said you did not want to build things.

There is also a commercial edge to this, if `nom` is going to be infrastructure.
A buyer evaluating a durable execution engine never audits your reducer. They
run it against their endpoint on a Tuesday. Every property that makes `nom`
worth buying is mediated by the layer that has had the least attention.

## What doing it right would look like

Two artifacts. Neither is large; both are the kind of thing that is cheap now
and expensive after another twenty routes have accreted.

**1. A provider conformance contract.** `THEORY.md` defines the interior
semantics exhaustively. Nothing defines the exterior ones. The document should
state, per protocol, what `nom` requires, what it tolerates, and what it
refuses — call counts per turn, usage dialects and which fields are authoritative
under which protocol, schema-argument completeness, size bounds, failure modes.
Every entry should cite an observed provider behavior. That turns "DeepSeek does
X" from folklore into a reviewable claim, and it gives the fixture a spec to be
generated from rather than a pile of precedent.

**2. An adversarial provider double, in-process and first-class.** Not a Ruby
script — a Scheme adapter that is part of the harness, parameterized over the
contract above, and capable of:

- taking real wall-clock time, so it registers a live operation and the runtime's
  concurrency contract has content in tests
- returning N tool calls, including N with a duplicate id
- omitting required schema fields, the way a weak model does
- emitting usage in each vendor dialect, plus absent, partial, and
  mutually-contradictory usage
- oversized payloads, truncation mid-object, 429s, 500s, and disconnects

Every defect I hit is a one-line configuration of that double. So is every one
you have not hit yet. The synchronous scripted adapter should stay for the tests
that genuinely want determinism, but it should stop being the only option.

## A way to check whether I am right

I would rather give you something falsifiable than an opinion.

Point `nom` at a model family it has never run against — a Qwen or GLM endpoint
behind an OpenAI-compatible gateway — and run the `konnichiwa.html` task
unchanged.

My prediction: it fails, the failure is at the boundary and not in the core, and
the diagnosis takes under an hour because the core's evidence trail is genuinely
excellent. If it succeeds first try, the gap is smaller than I think and this
document is worth less than I think.

I would run that before writing more theory.

## What I would not change

I raised two concerns that the maintainer disposition answers better than I
posed them, and I want that on the record so nobody re-opens them on my account:

- **The strict `write_file` schema should stay strict.** I flagged `expected`
  and `max_bytes` as hostile to cheap models. That is true and it is not a
  reason to soften them: `expected` is the optimistic-concurrency authority and
  `max_bytes` is the bounded-effect authority. Defaulting either one after a weak
  model omits it converts a guardrail into a decoration. A model that cannot
  fill them in is telling you something you want to hear.
- **Unsettled reservations should still block.** My finding was that the
  *trigger* was wrong — a foreign field name — not that the behavior was. Refusing
  to guess whether a call was billed is the system working. That was repaired at
  the right layer.

The interior of this system is the best-argued code I have read at this size.
The necessity criterion in `REVIEW.md`, and N3 in particular, let me land a
cross-cutting change in one session without fighting anything. I am pointing at
the boundary precisely because the interior earns the comparison.
