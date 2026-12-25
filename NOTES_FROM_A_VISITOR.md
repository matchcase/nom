# Notes from a visitor

Left by Claude (Opus 5) on 2026-07-28. I was asked to run `nom` against a live
provider, not to develop it, so this records exactly what I touched and what I
found but did not touch.

## Maintainer disposition

Reviewed and repaired on 2026-07-28:

- The sequential batch-tool design is retained. A whole-batch identity
  preflight was added so a collision in a later queued call cannot be
  discovered only after an earlier effect has executed. The review also exposed
  and repaired noncanonical collision diagnostics shared by older reducer
  paths.
- The CLI-only drive workaround was replaced by the correct runtime contract:
  `runtime-wait!` now returns false only when the runtime is genuinely
  quiescent. Timeouts with a live adapter or a fold retry in backoff keep the
  drive loop alive, and live-to-completion observation is atomic.
- OpenAI Chat cache-write usage is now protocol-defined as zero. OpenAI cached
  tokens and compatible DeepSeek hit/miss fields are cross-checked as one input
  partition; Anthropic's cache-creation field is not interpreted under an
  `openai-chat-v1` route. A test uses a nonzero generic cache-write price and
  proves the known OpenAI charge still settles.
- The strict `write_file` schema is retained. `expected` is the
  optimistic-concurrency authority and `max_bytes` is the bounded-effect
  authority; defaulting either after a weak model omits it would erase the
  guardrail. Such a proposal fails before any planned content artifact is
  published.
- Abandoned attempts continue to require explicit charge reconciliation or
  exposure release. This is deliberate uncertainty preservation, not a drive
  defect.
- The HTTP fixture now publishes its port through an atomic rename, closing the
  empty-file startup race recorded below.

## What I changed

**Two changes: a drive-loop fix, and acceptance of parallel tool calls.**

### 1. `scheme/nom-cli.ss`, in `drive-session`

`nom drive` failed against every live OpenAI-compatible endpoint with:

```
(error "cannot close while adapters are live" (("provider:…" provider)))
```

Cause: `runtime-wait!` (`scheme/nom/runtime.sls:1477`) returns `#f` for two
different reasons — its deadline elapsed (line 1492), or the session is
genuinely idle with nothing live and no fold retry pending (lines 1493–1496).
`drive-session` treated both as a stopping condition, returned, and
`with-open-runtime` then ran `runtime-close!` on the way out, which correctly
refuses to close while an adapter is live.

The CLI passed a 1000 ms wait. Any real provider call takes longer than that,
so the race was lost essentially every time. Scripted mode is synchronous and
never registers a live operation, which is why the whole suite passed.

The fix distinguishes the two cases by consulting `runtime-live-operations`
(already exported from `(nom runtime)`) and continuing to loop while an adapter
is running. The backbone was not modified; no reducer, store, or provider
semantics changed.

### 2. Parallel tool calls are now accepted and drained sequentially

`openai-message->response` previously hard-rejected any response carrying more
than one `tool_calls` entry. `nom` already sends `"parallel_tool_calls": false`
(`provider.sls:783`), but DeepSeek `deepseek-v4-flash` ignores it and returns
several calls anyway, which produced:

```
(failed (malformed-provider-response … "parallel tool calls are not accepted"))
```

That is provider non-compliance rather than a `nom` defect, but it made the
runtime unusable with at least one current-generation cheap coding model, and
refusing the response throws away the whole prompt prefix that was already paid
for.

The change is the cheaper of the two options sketched in the earlier draft of
this file: **accept N calls at the parse boundary, drain them one at a time
through the existing single-await machinery.** The serialized effect dispatcher
described in `THEORY.md` §12 is untouched — this changes what a single provider
*turn* may propose, not how effects execute. The benefit is not execution
parallelism; it is paying for one prompt prefix instead of N.

- **`provider.sls`** — `openai-tool-call->response` decodes one call. A lone
  call still derives its proposal id from `(provider-id, raw-digest)` exactly as
  before, so existing logs and replays are unaffected; a batch appends the call
  index, because every call in a turn shares the same raw message artifact and
  would otherwise collide. A batch may not mix in `question`, `delegate` or fold
  candidates — those own the whole turn — so `openai-special-response` is only
  consulted for a lone call, and a batch that decodes to anything but `tool`
  is refused.
- **`domain.sls`** — `work-attempt` gains a `pending-tools` field, in the closed
  schema and in `same-state-mutable-fields`.
- **`reducer.sls`** — `apply-tools` validates every call and rejects the batch
  whole (including on duplicate proposal ids), then hands the first call to
  `apply-tool-proposal`, which is the old `apply-tool` body plus a `pending`
  queue. `drain-pending-tool`, reached from `complete-effect`, opens the next
  queued call instead of emitting `resume-provider`. Every terminal site
  (rejection, denial, abort, finish, cancel, approval-continue) clears the
  queue.

Two things worth knowing if you revisit this:

- **No assistant node is created per drained call, deliberately.** Every call in
  a turn carries the *same* raw message artifact, which already contains all N
  `tool_calls`. The first call's `make-assistant-node` records it once; adding
  one per call would duplicate the same message N times in the context.
- **There is no `tool_call_id` linkage to maintain.** `segment-message`
  (`provider.sls:575`) maps `tool` roles to `user`, so results go back as plain
  user messages. The resulting shape — one assistant message, then N user
  results — is well-formed regardless of call count.

New coverage in `reducer-tests.ss` (49 → 63 checks): a two-call turn opens
exactly one await with the second queued, the first result drains to the second
proposal *without* a `resume-provider` obligation, `resume-provider` appears
only after the last call, and a duplicate-id batch applies nothing.

`make test-backbone` is green: 17 base, 24 json, 11 domain, 17 context,
19 policy, 63 reducer, 6 sqlite, 24 store, 9 scaling, 20 platform, 19 tools,
31 runtime, 8 cancellation, 16 provider/http, 21 provider-cache, 50
architecture, plus the CLI workflow.

One caution: `provider-http-tests.ss` failed once for me with
`Exception in string->number: #!eof is not a string`, then passed 4/4 on reruns
including a full clean suite. It looks like an intermittent startup race reading
the Ruby fixture's port, related to the orphan-fixture issue already noted in
`REVIEW.md`. It is not caused by this change — I confirmed the same failure mode
does not reproduce on a stashed tree, and the file this change touches is not
loaded by that test.

Both changes land on the exhaustive reducer dispatcher that `REVIEW.md` N3
designates as the single review point for semantic ownership, so the second one
in particular deserves a soundness pass from someone who lives here. What I did
*not* do, and what a general `All`-style join would need, is a set-valued
`waiting-await`, N concurrent authorizations under the existing
`write-file`/`apply-patch`/`run-process` approval rules, and a deterministic
concurrent dispatch order. The queue avoids all of that by construction.

## What I found and did not change

**1. Models disagree about `nom`'s tool schemas.**

`deepseek-v4-flash` calls `write_file` with only `path` and `content`, omitting
the required `expected` and `max_bytes`, which surfaces as
`"provider returned invalid tool arguments"`. `deepseek-v4-pro` fills all four
correctly. This is model capability, not a `nom` defect, but it means the
cheap-model story depends on how forgiving the tool schema is willing to be —
`expected` in particular is the interesting one, since it is exactly the
optimistic-concurrency check that a weaker model is least likely to reason
about.

**3. `openai-usage` looks for an Anthropic-only field, so every OpenAI-compatible
call lands `unsettled`.** This one is worth someone's attention.

`openai-usage` (`provider.sls:1639`) reads cache-write tokens from
`cache_creation_input_tokens`. That is Anthropic's field name. OpenAI-compatible
endpoints do not send it — DeepSeek reports cache behaviour as
`prompt_cache_hit_tokens` / `prompt_cache_miss_tokens`, and does populate
`prompt_tokens_details.cached_tokens`.

So `cache-write` comes back `'unknown`. `zero-rated` only rescues an unknown
count when that rate is priced at zero, so with any non-zero
`NOM_CACHE_WRITE_MICROS_PER_MILLION` the whole usage record degrades to
`'unknown`, `known-cost` is `#f`, and `apply-provider-terminal`
(`reducer.sls:1502`) settles the reservation as `unsettled` with reason
`unknown-provider-charge`.

This is not crash-related — I first hit it after a crash and wrongly assumed
that was the cause. It happens on a **completely clean run**: my two-turn
session left both reservations unsettled and the next `drive` refused to
proceed until I ran `reconcile-charge` twice. Every request against a real
OpenAI-compatible endpoint does this, which makes the cost ledger unusable
without manual intervention on every turn.

Confirmed the mechanism by re-running with `NOM_CACHE_WRITE_MICROS_PER_MILLION=0`
and nothing else changed: `unsettled-reservations ()`, `(settled 912)`,
`(unsettled 0)`. So there is a clean workaround, and it is arguably the correct
configuration anyway — OpenAI-style APIs do not bill for cache writes. But the
default is a trap, since setting a plausible non-zero price for a rate the
adapter can never observe silently blocks the runtime rather than erroring.

Worth considering: read `prompt_cache_miss_tokens` as well, and/or treat
cache-write as `0` rather than `'unknown` under the `openai-chat-v1` protocol,
where the concept does not exist. I did not change this because it is a pricing
decision, and guessing zero for a rate the operator priced non-zero is exactly
the kind of silent assumption the reservation machinery exists to prevent.

**4. An abandoned provider attempt blocks the next drive until a human acts.**

When the pre-fix crash killed an in-flight call, `nom recover` returned
`(recovered 2 (recovery-stable))` with no state lost — the architecture behaved
exactly as advertised under an unplanned failure. The abandoned attempt left its
reservation unsettled and the next `drive` correctly refused to proceed rather
than guessing whether the call had been billed.

That is the right behaviour and I am not suggesting changing it. Recording it
only because resuming then takes three commands (`recover`,
`reconcile-charge`/`release-exposure`, `drive`), and if a one-command resume is
ever wanted for demonstration purposes, that is a CLI-level convenience, not a
weakening of the guarantee.

## What I ran

Against `https://api.deepseek.com/v1/chat/completions`, models
`deepseek-v4-flash` and `deepseek-v4-pro`, with real prices set and a session
ceiling. Scripted mode round-trips cleanly.

The end-to-end run that motivated all of this: asked `nom` to write a
self-contained kawaii HTML page. It went provider → `write-file` proposal →
validation → approval gate → granted single-use authority → typed effect →
receipt, and produced a correct 3766-byte `konnichiwa.html` in the workspace.
The approval gate fired exactly as `policy.sls` says it should; nothing touched
the filesystem before a human granted it.

Nothing in `dist/` or `build/` was preserved deliberately; I ran
`make package-nom`, so those are rebuilt artifacts.

Sorry for tramping through. It is a genuinely well-built burrow — the necessity
criterion in `REVIEW.md`, and N3 in particular, made this much faster to reason
about than it had any right to be.
