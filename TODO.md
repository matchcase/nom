# Parked work

Written 2026-07-30, rewritten 2026-07-31 when the focus moved to the backbone.
`ISSUES.md` remains the record of *what is wrong*; this file is the record of
*what is queued*. `HANDOFF.md` covers running the hands-on walkthrough.

**The TUI is out of scope.** A near-complete overhaul is coming, so nothing
client-side is worth fixing first. Its open items are kept at the bottom so the
overhaul inherits them rather than rediscovering them.

## The review ledger is closed

Every finding in `ISSUES.md` is now `DONE` or `WONTFIX` with a recorded reason,
except `TUI-2` and `TUI-8`, which are client-side and deferred with the rest of
the TUI — **and `BONE-14`, opened 2026-08-01 and still open**, because its
repair is a decision about window budgeting rather than a patch. See §1g.

Two new findings were opened and closed the same day, both by asking what the
review had not looked at rather than by working the list:

- **BONE-7 (High)** — `nom serve` read a request line with no bound.
  `read-canonical`'s mebibyte cap only ever applied to input that was going to
  terminate anyway. 100 MB with no newline took the process to 3.0 GB resident,
  and what dies there is the holder of the exclusive write lease. Bounded at the
  read, with the queue behind it bounded by backpressure.
- **Crash durability had no real test.** The store tests inject their crashes
  inside `store-submit!`, which exercises the code path and nothing underneath
  it. `scripts/test-durability.sh` now SIGKILLs `nom drive` across the width of
  a drive and requires the store to verify, recovery to be stable, and an effect
  killed in flight to come back `in-doubt` rather than resolved.

Closed on 2026-07-31 from the existing list:

- **BONE-4** — the repaired branch now has executable evidence, confirmed to
  fail against the unrepaired classification with the driver returning
  `drive-limit` rather than `drive-stopped`. Three earlier attempts had blamed
  the payload; the actual obstacle was `binding-matches?` comparing identity,
  which is why nothing submitted as the local principal could ever become a
  duplicate of a delivery the runtime makes.
- **The dead allowlist** — `apply-verification` and `generate-fold` were allowed
  at creation and dispatched nowhere. Removed.
- **Scripted prices** — five mandatory rates for a provider with no account are
  gone; they stay mandatory wherever a request can actually be billed.

Standing `WONTFIX`es worth re-reading before anyone reopens them: SEC-11
(hardlinks), SEC-14 (`git-status` names dotfiles), BONE-5 (verification is not
tamper evidence). Each records what would change the decision.

## 1. Keep looking where the review did not

The two findings above came from the same question — what does this boundary
enforce that nobody checked? — and both were High. That the ledger is closed
says the reported problems are fixed; it does not say the system is sound.

**That pass has now been run**, against the three boundaries this section named,
and it found five more: BONE-8 through BONE-12, two of them High. All are fixed
and recorded in `ISSUES.md`. What the pass covered:

- **The tool adapters under a hostile workspace.** Two findings, both from one
  cause — a filename is bytes and `utf8->string` repairs invalid bytes rather
  than refusing them. Containment itself held: a FIFO, a dangling symlink, a
  mode-000 file and a symlinked directory component are each refused.
- **The provider HTTP boundary under a hostile server.** One High: the JSON
  number converted before its spelling was bounded. The transport posture
  (TLS, redirects, proxy, response bound, cancellation) was already asserted
  and held.
- **Concurrency.** One Low, about diagnosis rather than safety. The
  single-writer fence behaved correctly under a live drive from three
  directions: a competing writer, a competing reader, and SIGKILL.

Two bug classes account for four of the five, and both are worth grepping for
whenever new code lands: a lossy decode of external bytes, and a converter that
allocates before the bound is applied. `utf8->string`, `string->number` and
Chez's reader are the three known instances.

Still without an adversarial pass: the SQLite layer under a corrupted or
concurrently-modified database file beyond the truncation cases already tested,
and the reducer under a state assembled to be internally inconsistent rather
than reached by replay.

## 1a. What the live session showed

Run on 2026-07-31 against DeepSeek `deepseek-v4-flash` — note `deepseek-chat`
no longer exists, so the older `/tmp/nom-test/nom` wrapper is stale. Total
spend for the whole exercise was about $0.038.

The full path works end to end: tool proposals, auto-approved reads, an
approval carrying the complete operation, a grant, a durable write, and a
correct answer. Store verified at every step. SIGKILL with a real HTTP request
in flight left the provider attempt `lost`, the work attempt `failed`, and the
reservation `unsettled` with `unknown-provider-charge` — the driver blocked on
the unaccounted charge rather than guessing whether DeepSeek had billed, and
cleared once the operator released the exposure. That is the in-doubt protocol
applied to money, and it is the most convincing thing in the system.

One observation worth a decision, not yet a finding: a work turn that fails this
way is durably recorded as `failed` and visible in `status`, but the `chat`
projection shows the user's question with no answer and no indication that
anything went wrong. Whether failure belongs in the chat projection is a design
call, and it lands in the same place as the rest of the projection work.

## 1b. The backbone as the product: what blocks autonomy

Delegation works. A single prompt to `deepseek-v4-flash` spawned six to seven
work cells across the coding and research routes, with joins, and the root
split completed. Agents spawn.

What does not work is surviving anything going wrong. **A work turn is
single-shot.** `provider-response-error` (`scheme/nom/reducer.sls:2165`) turns
every provider response the domain will not accept into `finish-work …
failure`, and `child-failure` propagates that to the delegating parent, so one
rejected response anywhere kills the whole tree. Everything below takes that
path: a malformed response, an unknown response type, a duplicate cell kind, a
duplicate join, an entity-id collision, an unroutable cell kind, invalid tool
arguments, and `insufficient-cell-allocation`.

Two live runs, two different fatal instances:

- **A transient HTTP 503** from the provider. Fixed — bounded retry with
  backoff at the transport, which needed no domain change.
- **The model delegating recursively** until a cell could not fund another
  split: `(insufficient-cell-allocation 264781 408582)`. The cell died, and
  both parents died of `child-failure`. Three joins existed; the root
  succeeded and the nested ones did not.

The missing piece is a **recoverable model-error path**: when the domain
rejects a provider response, feed the rejection back as another turn in the
same work cell instead of finishing the work as failed. That is one function,
but it changes what a work turn *is*, so it needs decisions rather than a
patch:

- How many corrective turns before the turn really is failed, and are they
  funded from the same allocation?
- Is the rejection durable evidence in the context, or only a prompt-level
  correction?
- Does a corrected turn keep the same provider-attempt lineage or start a new
  one?

Do not fix this by making the advertised tool set depend on remaining budget.
Tools are part of the stable prompt prefix — `tool-bundle-separates-prefix`
pins that — so a budget-dependent tool list would fragment the prefix cache on
every turn.

**Both halves are now built.** Corrective turns landed as `ea39eae`: a
rejection the domain can act on (`malformed-provider-response`,
`unknown-provider-response`, `duplicate-cell-kind`, `unroutable-cell-kind`,
`insufficient-cell-allocation`) becomes another turn in the same work cell,
carrying `(rejected-response …)` in the invocation-local continuation, capped
at two corrections. A third delegation run then produced five cells and *no*
failures, where the two before it had lost two and five cells respectively.

The posture landed as `5e47104`: `NOM_POLICY=autonomous` at `init` selects a
policy whose every tool decides `auto`. It is fixed when the session is
created, not when it is driven, so the log records which posture a session ran
under. The dotfile escalation in `decision-for/footprint` still applies,
because it keys on the footprint rather than the rule — an operation reaching
a `.env` or an `.ssh` key withdraws its automatic decision and asks even here.
That exception is the one thing that can still park an unattended drive, and
it is deliberate.

## 1c. The unattended loop, end to end

Run on 2026-07-31 against `deepseek-v4-flash` in `/tmp/nom-test/auto2`, budget
$0.50. One prompt — write a FizzBuzz for 1..20, run it, report what you saw —
then `nom drive` with nobody watching.

Thirteen drive steps, one work cell `completed`, four effects `observed`, no
approvals at any point, store verified at 185 events. The file was written, run
under `python3`, and the output the model reported matches what `python3`
actually prints. That is the product: a prompt goes in, work comes out.

Worth noting for whoever tunes budgets: the first attempt used a $0.025
ceiling and failed with `(session-budget-exceeded 25131 25000)` *before*
spending anything, because a turn reserves against the most expensive class up
front. The refusal is correct; the number was mine.

A second unattended run (`/tmp/nom-test/auto3`, split threshold 40, $3.00) took
the delegated path: build a `wc` clone, test it against the real `wc`, report
both. Three work cells, **all completed**, twelve effects, no approvals, store
verified at 482 events. The clone's output matches `wc` on the sample it wrote
for itself.

That run also produced the first live instance of a precondition earning its
keep. One `write-file` came back `aborted-before-start` with `(tool-rejected
precondition-failed)`: the model proposed writing `wc.py` with `expected
(absent)` when it had already written it. The write never happened, the cell
took the rejection as a tool result, and it still completed. An unattended
agent working from a stale picture of the workspace is exactly the failure
this guard exists for, and it is the reason auto-granting writes is survivable
at all.

## 1d. What the other harnesses actually do

Read on 2026-07-31 from source — shallow clones of `hermes-agent`, `opencode`
(now `anomalyco/opencode`), `openclaw`, `codex` and `pi-mono`, plus Claude
Code's published docs, which is all there is for it. Two findings changed our
code the same day (`d1b04c2`); the rest is calibration.

| | corrective turns | retry cap | jitter | unattended floor |
|---|---|---|---|---|
| nom | 2, dedicated | 3 | yes | dotfiles still ask |
| Hermes | turn budget | 3 | ±50% | hardline patterns never bypass |
| opencode | turn budget | **none** | none | deny-by-default when not `--auto` |
| OpenClaw | turn budget | 2 (none on create) | configurable | non-interactive denies |
| codex | turn budget | 4–5, ceiling 100 | ±10% | sandbox replaces the human |
| Claude Code | undocumented | 10, or 300 in CI | not documented | `rm -rf /` circuit breaker |
| pi mono | not found | 3 | −25% | not found |

What we took from it:

- **The transient set must be a range.** Ours enumerated 500/502/503/504 and so
  never retried a 529, which is how an Anthropic-compatible endpoint reports
  overload. OpenClaw enumerates and has the identical hole. Fixed.
- **Backoff needs jitter and ours had none.** Every harness with a bounded
  retry dithers; we were the only exception, and we are the one that runs a
  delegated tree of cells against a single endpoint, so lockstep retry is worse
  here than anywhere else. Fixed.
- **Unbounded retry is a live bug class, not a hypothetical.** opencode's
  `SessionRetry.policy()` has no attempt ceiling by construction and its own
  issue tracker carries the multi-hour retry storms that result (#21960,
  #25041). Our cap of 3 is at the low end and deliberately staying there.
- **A dedicated corrective-turn counter appears to be ours alone.** Everyone
  else feeds a rejected tool call back and lets the general turn budget stop
  it. Ours is stricter — two corrections, funded from the cell's allocation —
  which is defensible, but it is a difference to watch: two may prove tight
  against a weaker model that needs three tries to get a schema right.
- **Nobody ships a true bypass.** Hermes keeps unbypassable hardline patterns,
  Claude Code keeps an `rm -rf /` circuit breaker, codex substitutes a sandbox.
  Keeping the dotfile escalation under `NOM_POLICY=autonomous` is the norm, not
  a deviation from it.
- **Turn caps default to unbounded** in opencode, OpenClaw's core loop, and
  Claude Code's headless mode. Ours is bounded by budget instead of by count,
  which is a better axis and worth saying out loud when comparing.

Not established, and not to be repeated as fact: Claude Code's malformed-tool
handling (closed source, undocumented), pi mono's caps and unattended mode,
codex's default interactive turn cap, and whether opencode persists per-message
or per-turn. Hermes carries an unresolved internal contradiction — its
`iteration_budget.py` docstring says 500/50 while `agent_init.py` wires 90.

## 1e. Cost, and what the prompt was actually made of

Chased on 2026-08-01 from the `auto3` store, because $0.21 for a `wc` clone is
not a price this can be sold at.

**The prefix cache was a false lead, and it is worth writing down why so nobody
re-opens it.** The layout is correct: messages 0–7 of one turn are byte-identical
in the next, append-only, with the volatile block at the tail where it belongs.
Replaying a stored request scored 10,624 of 10,660 tokens cached. But a *cold*
prefix extended 30 seconds later scored **zero**, and only at ~90 seconds did
hits appear. DeepSeek's cache materialises on a delay of about a minute, so an
autonomous loop whose turns are seconds apart cannot benefit from it no matter
how the prompt is arranged. The 256/896 figures nom recorded were accurate
reporting of a real miss. Do not spend more time here.

**The real defect was ours.** The assistant context node pointed at the raw HTTP
response body, so every later turn re-sent the earlier turns' `reasoning_content`,
`usage`, `system_fingerprint`, `id`, `created`, `logprobs` and `finish_reason` --
53% of the largest live request, compounding. Fixed in `e5d7cd8` by projecting
to `role`, `content` and `tool_calls`. The raw body is still published and still
cited by the usage record, so evidence is unchanged.

Same task, same settings, before and after:

| | calls | input tokens | peak context | cost |
|---|---|---|---|---|
| `auto3` | 10 | 185,026 | 29,236 | $0.2105 |
| `auto4` | 9 | 121,473 | 20,836 | $0.1424 |

One sample of a nondeterministic workload, so treat it as a third off rather
than a measurement. Output reasoning tokens, tool results and user segments are
untouched and are now the bulk of what remains.

## 1f. Lessons from reasonix, a research prototype, opencode and Hermes

**reasonix** (`esengine/DeepSeek-Reasonix`, Go, "cache-first DeepSeek agent").

- A warning worth pinning: DeepSeek thinking-mode **400s an assistant
  `tool_calls` turn whose `reasoning_content` key is absent**. Their gate
  excludes flash and fires for `deepseek-reasoner`, `-r1` and `-pro`. nom is
  immune for a structural reason, not a lucky one -- it never sends native
  `tool_calls` assistant messages, rendering history as text inside
  `(nom-context-segment …)` fences. **If nom ever moves to native tool-call
  messages, `e5d7cd8` becomes a 400 against reasoning models.**
- Their `NormalizeMessages` returns the same backing array when the history is
  well-formed, explicitly to keep the prefix-cache key stable. nom already has
  this property; it is worth not losing.
- **Anthropic caching is explicit and nom has nothing for it.** They place
  `cache_control: ephemeral` on the last system block and the last block of the
  last message, ≤2 of the 4 allowed. Anthropic caches *nothing* without
  breakpoints, and unlike DeepSeek's it is immediate rather than lagged -- so
  the §1e finding does not transfer, and an Anthropic route would actually
  benefit. This is the concrete gap if nom ever targets Anthropic.

**Repair feedback.** An unverified research prototype suggested feeding
the **full verbatim** typechecker error back to the model. In `b01fbc3`,
the model-authored branch started forwarding the decoder's own message
instead of the bare tag. A regression test covers this change. The correction
cap rose from 2 to 4 on separate grounds, based on the asymmetry argument
and the four external harnesses that allow unlimited corrections.

**opencode / Hermes.** The finding is a gap in nom's tool set: opencode ships
`grep`, `glob` and `lsp` as first-class tools, bounded at 100 rows with an
explicit truncation marker. nom has `read-file`, `list-files`, `git-status`,
`write-file`, `apply-patch`, `run-process` and no search at all, so a model
working in a real repository must shell out through `run-process` -- which is
`opaque` containment, the least constrained adapter nom has, for what should be
the most ordinary read-only operation. Under `NOM_POLICY=autonomous` that is
also auto-granted. A path-checked `search-files` with a bounded result set would
be strictly safer than the status quo *and* cheaper than list-then-read. This is
the next thing to build.

## 1g. nom on nom, and what the first real repository task broke

The `search-files` tool landed (`4551de7`), and the live run that proved it
also proved it could lie: a file above the read bound was skipped silently, so
an empty result read as absence and the model reported a constant "not defined
anywhere" that is defined on line 2188 of `reducer.sls`. Fixed in `8efe513` by
giving completeness three values — `complete`, `truncated`, `partial` — and
naming the unsearchable files. Same query afterwards: 2 calls and $0.0079 for
the right answer, against 5 calls and $0.0441 for the wrong one.

Then nom was pointed at its own `scheme/` tree for a real audit task, which is
the thing this section has been building toward. It failed, and the failure was
worth more than a success would have been. Two findings, both High:

- **BONE-13 (DONE).** A tool-result node was estimated at its receipt envelope
  rather than the file the renderer splices into it. Fourteen nodes accounted at
  10,750 bytes compiled to 171,855. Every fold bound reads that field.
- **BONE-14 (DONE).** Nothing bounded cumulative context inside one request, and
  the fold structurally cannot fire there — `protocol-boundary-closed?` needs a
  terminal work-request, and nothing is terminal mid-request. The only backstop
  was a fatal `ensure` at compile, so the cell finished `failed`, no file was
  written, and `chat` showed the question with no answer. Repaired with
  `route-context-allowance` and a corrective turn, plus a window default that
  was four times too conservative because it was counting bytes with a token's
  number.

This also closes out the prediction in §1f. Of the three paths flagged as never
having run for real, one — the search tool — was built and immediately found a
defect in itself; the second, context folding, turns out never to have fired in
any session at all and cannot inside a request. Delegation under real load is
still untested.

**The audit task still does not complete, and that is now a different problem.**
The re-run ended cleanly — four corrective turns, `(context-exhausted 147383
122176)` on the record, store verified at 354 events — but it ended without the
report, having spent 42 `read-file` calls and $0.29 to fill its allowance. The
harness now behaves correctly under a model that manages its context badly;
it does not make the model manage it well. Three things would, in rough order
of expected value:

- **Cross-request folding has never been exercised either.** It can fire between
  requests, and BONE-13 means its bounds are only now reading honest numbers.
  A session that answers, folds, and continues is the intended shape for a long
  job and has not been run.
- **`read-file` returns whole files where a search would do.** 42 reads against
  14 search calls on a task that was entirely a search. Nothing tells the model
  what its remaining allowance is, so it cannot budget; `search-files` results
  are an order of magnitude smaller than the files they come from.
- **A task this size wants delegation**, which is the third untested path. Each
  cell gets its own allowance, so an audit split across cells has several times
  the context of one that is not.

## 1h. The fold has now run

It had never fired, in any session, ever. Getting it to took four repairs, and
three of them were the same defect in three places: **how big is a context
node?** was spelled three different ways, and two of the spellings read the
cited artifact's length — a receipt envelope of a few hundred bytes standing in
front of a whole file.

- `select-fold-source` totalled `token-estimate`. Correct, and the only one.
- `bounded-prefix` read the artifact, so a source bounded at 48,000 bytes could
  render as several hundred thousand — and that bound is what
  `validate-provider-capacity!` reserves the fold's room from.
- `activate-fold` read the artifact to decide whether a summary was reductive,
  so a summary that compacted a hundred kilobytes into three looked like an
  expansion and was refused as `candidate-not-reductive`. This is the one that
  made folding impossible in precisely the case folding exists for.

`node-byte-estimate` is now the single function that answers the question.

The fourth repair was a gap between two ceilings that I introduced with
BONE-14: the allowance (122,176 by default) sits below the policy's fold mark
(195,904), so a history parked between them had its tool turns refused with
nothing scheduled to compact it. The driver now folds at whichever comes first.
Found by arithmetic before the live run rather than by the live run, which is
the first time in this sequence that has happened.

**Live, three sequential turns against `deepseek-v4-flash`** (`auto10`, window
200,000): three folds requested, **two activated**, one correctly declined as
genuinely non-reductive. All three questions answered correctly — including two
exact line numbers checked against the source — store verified at 327 events,
$0.076 for the session. The first run of the same script before the
reductiveness fix (`auto9`) had two folds fire and both refuse.

What this does not yet show: a fold whose source is itself a summary
(gigafolding), and whether a long session's cost curve actually flattens. Both
want a longer run than three turns.

### And then inside a request

`e59d346` makes a request able to fold before it finishes. That was a
THEORY-versus-implementation divergence, not a new idea: §10.5 defines closure
as not splitting an atomic accepted transition and says active attempts and
awaits "do not sit inside a foldable segment waiting for a future node",
because the `ActiveProtocolProjection` carries them. It explicitly calls
request terminality the misleading stronger reading, and requires that one
unresolved protocol must not block every later checkpoint — which is exactly
what the code did, because the only node ever minted closed was the
verification node a request emits when it finishes.

Two things were verified before touching the certificate, since the fold rests
on them: `resolve-context-head` already forwards a stale head through
`rebased-from` links and through an activated fold's summary, and
`relevant-protocol-view` renders active protocol entities separately from the
context path. So a live attempt whose head is folded away resolves forward, and
folding a result cannot remove live protocol state from a prompt.

It works, and it is not yet enough. Running the original audit again:

| | drive | outcome |
|---|---|---|
| before (`auto8`) | 27 steps | `(context-exhausted 147383 122176)`, no fold possible |
| with in-request fold (`auto11`) | halted | `driver-error` on a refused fold — BONE-15 |
| after that fix (`auto12`) | 31 steps, clean | `(context-exhausted 149418 122176)`, one fold superseded |
| after BONE-16 + BONE-17 (`auto13`) | 28 steps, clean | `(context-exhausted 177488 122176)` ×4, **no fold requested at all** |
| after BONE-18 (`auto14`) | 83 steps, clean | both byte bounds under half, every fold refused on **node** counts — BONE-19 |

**BONE-16 (DONE).** The fold's summary takes a provider round trip, and the
request kept appending tool results throughout, so the rebase bound was blown
before the summary landed. Raising it 16,000 → 96,000 changed nothing, because
a bound moves a race rather than settling it. A lineage now stops growing while
its own fold generates, and only that lineage: `select-ready` holds back tool
dispatch and new turns on a lineage whose fold is in `generating` with its
provider still unobserved. That contradicts a deliberate comment ("a fold is an
asynchronous continuation, not a stop-the-world phase") written when folds could
only run between requests, where waiting costs nothing — the comment is kept and
qualified rather than deleted.

Both halves are separately load-bearing and separately tested, which mattered:
the dispatch hold alone passed until the scenario was reshaped to emit
multi-call turns, and the turn hold was only added after a live cell burned all
four corrections on refusals while its own rescue was in flight.

**Superseded in part by A3 step 5(d).** The dispatch half is gone. It existed
because a *rebase* had to be validated against a lineage that had stopped
moving; activation appends now, so a result landing behind a summary is simply
not covered by it, and tools run throughout a fold. The turn half stays, for
the second reason above and only that one: a cell over its allowance is refused
`context-exhausted` on every turn until the summary lands and spends a
correction each time. In its place is a hold aimed at the fold rather than at
the session — an append needs a protocol-closed head to land on, so the
*activation* waits for one instead of throwing the summary away and buying it
again. `architecture-tests` pins it: without it the allowance-driven scenario
supersedes one fold `head-not-protocol-closed` every run.

**BONE-17 (DONE)**, found while building those scenarios and not previously
suspected. `schedule-fold!` submitted under `(driver-id runtime 'request-fold
fold-id)`, an id that is stable while the payload carries a moving causal
frontier and clock. A refused fold leaves no entity, so the same source was
re-derived and re-submitted under a bound id forever — `idempotency-conflict`
every step, invisible, because BONE-15's skip is what keeps the drive alive.
The id now covers the source digest and the clock. **This one has no regression
test**: break it and all 21 suites stay green. Reassessed when the fold
machinery was kept (A3 step 5 (f)/(g) reversal): the defect needs
`validate-fold-source` to fail between source discovery and submission, which
happen inside a single drive step, so no public surface can stage the race
deterministically -- a regression test would need a seam built for it, which
is more machinery than the guard is worth while `driver-id` covers digest and
clock by construction. Known gap, kept deliberate.

Worth noticing about the test suite rather than the code: the *original*
in-request fold scenario in `architecture-tests.ss` passes and *cannot* fail the
BONE-16 way, because its callback adapter is synchronous and nothing appends
while a summary generates. Same shape as the defect this whole sequence opened
with. The two new scenarios use a provider that holds its round trip open and
reports whether anything landed behind it.

**BONE-18 is what `auto13` actually found**, and it is why that run is not the
end-to-end evidence it was meant to be. No fold was requested at all: every
attempt was refused at submission with `fold-source-stale
(invalid rebase-bound-exceeded)` on its *first* try. Fifteen nodes, 177,520
bytes, three of them protocol-closed. `max-source-bytes` bounds what is left of
a split and `max-rebase-bytes` bounds what is right of it, both 96,000 — so
splitting at the closed node at 11,574 leaves a 165,946-byte tail, and splitting
at the closed node at 177,488 leaves an oversized source. Neither legal split
point is legal. One turn issued five parallel `read-file` calls totalling
165 KB and nothing closes until a turn ends, so the closed nodes are further
apart than the two bounds together allow. That also explains why raising
`rebase-bytes` "changed nothing" for `auto12` and would have fixed `auto13`:
the two sessions fail on opposite sides of the same partition, and no single
constant is right for both.

Since stated as arithmetic rather than as a symptom. A legal split exists only
when `source + rebase ≥ ceiling + 2 × turn`, where a turn is the largest history
one turn can put between two consecutive closed nodes. The shipped route needs
269,632 and has 192,000, so it was never foldable in general — `auto13` is the
first history that happened to close in the wrong two places, not bad luck.

Both halves are now fixed. A stalled drive says why it is not folding
(`7c6a01f`) — the thing that previously took an instrumented replay of a cloned
store to learn. And `route-segment-limit` is solved from the split-window
inequality instead of being the fold trigger capped at 64 KB (`b6ca75e`), so
the guarantee holds by construction and `validate-provider-capacity!` refuses a
route that cannot meet it rather than letting it discover the arithmetic
halfway through a session. A turn is bounded at two calls, with the excess
dropped and the recorded turn projected to match.

The shipped route pays for this in read size: 32 KB per call instead of 64 KB,
two calls to a turn. Test routes were resized to hold their previous segment
limits, so their scenarios are otherwise unchanged.

**BONE-19 is what `auto14` found**, and the pattern is now the point. Each
re-run launched to prove the last fix instead found the next defect in the same
place: `auto12` found BONE-16, `auto13` found BONE-18, `auto14` found BONE-19.
The byte repair held — `auto14`'s source sat at 67,394 of 150,000 and its tail
at 93,280 of 152,400 — and the fold was refused anyway, on a 41-node tail
against a bound of 16. The node counts partitioned the path exactly as the byte
bounds did, and unlike the bytes they could not be solved: nothing bounds how
many nodes a turn emits. They are deleted rather than resized.

`auto14` also cost $1.06 against `auto13`'s $0.33, for 83 steps and no
`audit.md`. That is the byte repair working: the session no longer dies at the
ceiling, so it ran three times as long before stalling on the node bound.

**BONE-20 and BONE-21 were then found by review rather than by a run**, which is
the first time in this sequence that has happened. The question BONE-19 left was
not "what breaks next" but "what else in the fold path is a bound checked
without anything proving it can be met", and asking it directly produced two
more without spending a dollar.

- **BONE-20 (DONE, `6b205c1`)** — `max-covered-pins`, the last count in
  `fold-limits`, and the same defect as the node bounds with one thing worse:
  a `(global)` pin is covered by *every* source, so narrowing the selection
  cannot relieve it. Past 128 pins, folding is off for the life of the session.
  Deleted, because the bytes it stood for are already refused at `nom pin` by
  the `runtime-submit!` capacity preflight — earlier, and where someone can act
  on it.
- **BONE-21 (DONE, `e54df5d`)** — the source bound was required to hold one
  *segment* when it must reach one whole *turn*. Between the two units sits a
  band of routes that admit every node offered and still stop short of the
  first node the fold could split at. The split-window check cannot cover it:
  `route-segment-limit` is solved from that window, so the window holds with
  equality for any bounds at all and constrains only their sum.

Both shipped with the coverage that would have caught them, because neither had
any. That is now the recurring finding about the suite rather than the code:
**BONE-17, BONE-19 and BONE-20 were each reproducible by reverting the fix while
all 18 suites stayed green**, and none of `validate-provider-capacity!`'s five
refusals had a test that identified which one fired.

**What is still owed is the live re-run**, now of BONE-19 through BONE-21. Three
consecutive re-runs have refuted the fix they were launched to confirm, so there
is still no end-to-end evidence that a real session folds and finishes, and no
reason to assume these are the last ones until a run produces it. What has
changed is that a run is no longer the only instrument: two of the last three
findings came from reading the bounds, which is cheaper and was not tried until
now.

## 2. Benchmark against opencode and comparable harnesses

First smoke exists: `research/BENCHMARK-SMOKE.md` (four environments +
crash-resume demo, live) and `research/FANOUT.md` (delegation economics).
What remains of this section is repetition and breadth, not a start.

Undecided and worth settling before measuring: what is being compared. The
interesting axes are not the same ones opencode optimizes for.

- Replay and startup cost as a session grows — the scaling suite already reports
  10,000 entities at roughly 1 s append / 2 s replay, which is a number to
  compare rather than a benchmark.
- Crash and resume behaviour. This is the differentiator, and no comparable
  harness has an equivalent to measure against, so the honest form is a
  demonstration rather than a race.
- Cost accounting accuracy against a real provider bill.
- Wall-clock per completed request, which is where the comparison is least
  favourable and most likely to be what anyone actually asks about.

## 3. Setup weight, what is left of it

`nom-tui` with no arguments works, and the scripted path no longer demands
prices. A first run against a *real* provider still needs the credential, the
endpoint, an implementation id, a deployment id, a verification mode, and the
five prices. The prices are load-bearing there and should stay.

Open, not decided: what a missing store should say. Opening one that is not
there reports the backbone's `path does not exist or cannot be resolved`, which
names neither the store looked for nor what to run. A patch adding an actionable
message was written and **declined** — do not re-apply it without asking what
the objection was.

## 3a. What the review pass left open

Ordered by what I would do next. BONE-20 and BONE-21 came out of asking one
question — *which bounds are checked without anything proving they can be met* —
and the first four items below are the rest of that question, plus the one thing
no amount of reading substitutes for.

1. **The live re-run (`auto15`).** Unchanged and still first. Roughly $1 of real
   credits, `dist/` is built from the current head. Nothing offline has yet
   produced a session that folds and finishes, and three consecutive runs each
   refuted the fix they were launched to confirm. Needs asking before spending.

2. **An offline replication of the `auto14` shape.** This is what would make
   item 1 a confirmation rather than an experiment. The existing in-request fold
   scenarios use an adapter that holds its round trip open, which is what caught
   BONE-16 — but none of them builds a history long and awkward enough to
   exercise the *selection* arithmetic. A scenario that accumulates a realistic
   path against a scripted provider and drives to a landed fold would have
   caught BONE-18 and BONE-19 for free, and would catch the next one. It is the
   highest-value test in the backlog and the only item here that is real work
   rather than an afternoon.

   **Built** (commit `d0a4df1`) as `accumulate-tests`, its own suite in
   `make test-backbone`. The adapter answers every resume with exactly one
   `read-file` call -- the one detail that turned out to matter: single-call
   turns mint each result closed mid-request, where a multi-call turn lands in
   the auto13 trap and nothing is foldable until the turn ends -- so four
   ~60 KB reads cross the mark while the request is live and folding runs as a
   cascade of small onion folds beside the work. Asserted: every fold landed
   (`activated`), every source ended on a legal boundary with at least one
   multi-boundary run among them, five provider rounds for four reads and an
   answer (no corrections), summary visible in the final view. Confirmed by
   break twice: scheduling disabled fails it on an empty fold ledger;
   narrowing selection to single-boundary sources -- BONE-19's partition defect
   class -- turns landed folds into rejections. What it does not cover: a
   fold whose source is itself a summary under accumulation (the gigafold
   scenarios hold that), and wall-clock pacing.

3. **`validate-fold-source`'s other refusals are uncovered.** `rebase-bound-exceeded`
   is tested and `source-stale` is exercised incidentally. `source-missing`,
   `source-not-protocol-closed`, `source-digest` and `covered-pins-stale` are
   not. Lower stakes than the capacity checks — these refuse-and-reselect rather
   than wedge — but that is exactly what was said about the covered-pin bound
   before anyone looked at it.

   **Resolved** (commit `8eb6cb2`). Three of the four are now pinned to their
   own clauses in `context-tests`, each disturbing exactly one input of an
   otherwise valid source (`a-tampered-source-digest-refuses-it`,
   `a-stale-covered-pin-digest-refuses-it`, `an-open-tail-refuses-the-fold`),
   and each was confirmed by disabling its clause alone and watching exactly
   that named check fail. The fourth, `source-missing`, cannot fire: the
   staleness probe ahead of it matches every expected id positionally against
   nodes resolved out of the rendered view of the same state, so a source
   naming an absent entity always fails as `source-stale` first. Deleted, with
   the trace recorded where the branch used to be.

4. **Does a deterministically-refused fold candidate cost money to retry?**
   Open question, not a known defect. The attempt cap at `reducer.sls:2153` is
   `(< attempt 2)` and applies to `transient?` provider states; a summary
   refused as `candidate-not-reductive` is a *deterministic* rejection at
   `validate-fold-candidate`, on a fold that has already paid for a provider
   round trip. Before BONE-17 a re-derived source hit a bound input id and spun
   for free. After it, the id covers the source digest and the clock, so the
   same source re-submits under a *new* id — and if a failed fold does not
   suppress the next request for the same source, each spin is a fresh provider
   call. Worth an hour to answer definitively; `auto14`'s $1.06 for 83 steps is
   consistent with either explanation.

   **Answered: no.** Traced end to end. A candidate refused at activation
   closes as `superseded` or `rejected` (`reducer.sls` `close-fold-candidate`);
   `rejected` -- which covers `candidate-not-reductive` and every
   `candidate-invalid` -- carries retry-class `deterministic`. The driver's
   single submission site, `schedule-fold!`, consults `next-fold-attempt`
   (`runtime.sls`) with the latest attempt for the same source-key and
   configuration generation, and that function returns `#f` for anything
   except `transient` (capped at two retries) and `superseded`/`manual-requested`.
   So a deterministically refused source is attempted exactly once per
   configuration and never again; BONE-17's digest-and-clock id is the second
   lock behind that first one. A *changed* configuration deliberately resets
   attempts, which is legitimate -- the summary prompt changed. Different
   source-keys each get their one attempt, bounded by the number of legal
   split points. `auto14`'s $1.06 was ordinary turn spend across 83 steps, not
   fold spinning. The comment at the skip in `schedule-fold!` already stated
   the conclusion; it is now traced rather than asserted.

5. **`fold-limits` has changed arity twice and stores carry it.** Six fields to
   four (BONE-19) to three (BONE-20). A store written before either change fails
   `parse-fold-limits` on replay, which is loud but unhandled — there is no
   migration and no version on the form. Fine for a pre-release with test
   stores, and the right moment to decide that deliberately is before the first
   store somebody cares about.

## 4. Small things noted but not written up

- `NOM_SCRIPT` restarts the runtime per process — a README note, not a defect.
- The `/tmp/nom-test/nom` wrapper's prices are deliberate over-estimates of
  DeepSeek's list rates. Replace with real numbers before trusting any cost
  figure from that session. The wrapper also still names `deepseek-chat`, which
  the API no longer serves; `/tmp/nom-test/live/nom` uses `deepseek-v4-flash`.

## Deferred with the TUI overhaul

- **The UI renders raw s-expressions.** Flagged during the walkthrough. Find
  exactly where canonical forms reach the panes before proposing anything.
- **TUI-8** — a deeply nested value can overflow the stack in `lexpr`'s
  recursive `Drop` and abort the process. Mitigated, not fixed, by the depth
  bound TUI-9 put on the canonical reader. A real fix is an iterative teardown.
- **TUI-2** stays PARTIAL only because `respond` has no content binding.
- The unresolved question behind the overhaul: this client's concurrency model
  was derived from first principles without consulting any of the many existing
  Rust agent-harness TUIs. Compare against a reference before rebuilding.
