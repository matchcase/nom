# The race ladder: staged evaluation for nom

The DIY-car plan: smoke (does it run) -> small-town race (our envs,
scored) -> rally (external open-model benchmarks). This file records the
ladder's first two rungs with real numbers.

## Rung 0 — ignition (`make smoke`)

Five organ groups, offline, scripted: protocol arc, authority
(granted/consumed), a refused response -> honest failure, a failed effect
that does not kill the session, cold cache miss. Plus the fast organ
suites (oracle-registry, human-oracle, fold-tool). smoke.ss
alone runs in ~0.9s; the whole `make smoke` target is ~4.7s, the linter plus
four interpreter startups.

Two groups were renamed in a review pass: `gate` never reached the uniform
gate and `mending-cascade` tested neither mending nor cascade. Those
mechanisms are pinned in reducer-tests and context-tests instead, where
they can actually be observed.

Green before every commit -- and, since the review pass, in CI
(`.github/workflows/ci.yml`), which is what makes that claim checkable by
anyone but the person who typed it.

## Rung 1 — small-town race, first results (2026-08-25)

Every environment run end-to-end through `bench/run-env.sh`: seeded
workspace, `nom drive` against a live provider, the environment's own
check.py as mechanical verifier, independent checker cross-check, store
verified by replay.

### ox-alpha-free (via opencode zen gateway) — 9/9

| environment           | wall  | store              | turns/notes                     |
|-----------------------|-------|--------------------|---------------------------------|
| fizzbuzz              | 56s   | fizzbuzz-ox        | self-ran check before answering |
| wordcount             | 121s  | wordcount-ox       |                                 |
| needle                | 116s  | needle-ox          | 9 turns                         |
| fixcalc               | 82s   | fixcalc-ox         | 6 turns                         |
| roman                 | 582s  | roman-ox           | longest single env              |
| data-pipeline         | 211s  | datapipe-ox        | CSV -> JSON aggregates          |
| implement-from-spec   | 79s   | implspec-ox        | TTL cache from written spec     |
| multi-file-refactor   | 347s  | multifile-ox       | rename across files + imports   |
| fanout (delegation)   | 445s  | fanout-ox          | parent + 3 child cells, one join |

Each row above names the store its numbers come from. All were re-checked:
right model recorded, one `completed` work-request, `verify-store` valid.

**Correction, and its discharge.** This table first read 9/9 while carrying
a fanout row at 45-98s that no ox-alpha store backed: all three fanout
stores were `deepseek-v4-flash`, the newest predating the sweep by a day. A
review pass cut the table to 8/9 and recorded fanout as owed.

It has since been raced. `fanout-ox` is a real ox-alpha-free run at 445s —
652 events, `(model "ox-alpha-free")`, checker pass, store valid, four
work-requests (a parent and three child cells) resolving through one join.
The sweep is 9/9 again, and this time every row has a store.

## Re-race after the harness pass (2026-08-25, later)

Five environments re-run through the hardened `bench/run-env.sh` and the
PACKAGED binary rather than the source CLI — the whole-program build had
been broken since August 3, so every earlier race paid ~1s of library
loading per nom invocation instead of 38ms.

| environment         | wall  | store          | checker | store |
|---------------------|-------|----------------|---------|-------|
| fizzbuzz            | 80s   | fizzbuzz-p1    | pass    | valid |
| needle              | 99s   | needle-p1      | pass    | valid |
| data-pipeline       | 196s  | datapipe-p1    | pass    | valid |
| fanout              | 445s  | fanout-ox      | pass    | valid |
| multi-file-refactor | 496s  | multifile-p1   | **fail**| valid |

Every run emitted a machine-readable `VERDICT` row rather than being read
off by eye, `verify-store`'s exit code was checked rather than swallowed,
and every run recorded its own assessment — `assessed=yes`, the first time
that path has ever executed. No fold fired in any of them: at the default
window there is no fold pressure, which is why the forced-fold geometry
below is a separate run and not a by-product of these.

**multi-file-refactor failed, and it passed at 347s in the earlier sweep.**
Same environment, same model, same default window, no folds either time.
`drive_rc=0` and `store=valid`: nom drove the session to completion and the
store replays: what differs is the work the model produced. Recorded as a
model outcome, not a harness one — and as a reason the single-attempt
`n=1` numbers in the table above it should not be read as capability
measurements. pass@1 on one sample is a coin, not a score.

## Forced-fold re-run (2026-08-25)

Same geometry as the fold soak (window 48k, source 16k, candidate 2k,
tail reserve 24k) on data-pipeline, ox-alpha-free, packaged binary.
Store `datapipe-fold-p1`, 338 events, replay valid.

| requests | activated | rejected | failed | task | wall |
|---|---|---|---|---|---|
| 4 | **2** | 1 | 1 | **fail** | 429s |

Folds fired under real pressure and two activated, so the compaction path
works end to end with the schema, the response decoder and the validator
all reading the candidate bound — which is what this run existed to test,
since the decoder was reading the tail reserve until this session.

The task failed. `pipeline.py` was written; `report.json` was never
produced, so the model wrote the program and never ran it. The obvious
suspicion — that compaction ate the instruction — is wrong and was checked
rather than assumed: the stimulus node is still the head of the compiled
path after both activations, and the eight summary segments sit behind it.
The instruction was in front of the model the whole time.

So this is a model failure under compaction pressure, not a harness failure
under it, and the honest reading is narrower than either "folds work" or
"folds break tasks": folds activate correctly, and a session under heavy
fold pressure is a harder session for the model than the same session
without it. The earlier soak's "task still passed" was one sample; this is
a second, and it went the other way.

Zero harness failures across the eight runs. Every failure observed was
model-side and surfaced through structured refusals. Note that the runner
swallowed `verify-store`'s exit code at the time, so "store replay
verified" then rested on reading the output rather than on the exit
status; it no longer does, and the eight stores were re-verified for this
correction.

### deepseek-v4-flash — subset raced, 2/2 + earlier 4-env sweep

fizzbuzz 17s ($0.007), needle 14s. Prior smoke: 4 environments ~$0.15;
fanout $0.069-$0.092 with delegation.

## Signals worth acting on

1. **Latency tax of thinking models**: ox-alpha is 5-7x slower than
   deepseek on toy tasks because it reasons before every tool call.
   Harness-level mitigation later: skip-reasoning hints per tool, or
   speculative candidates where only verification matters.
2. **Prefix caching works on both providers** -- cache-read tokens appear
   on continuation turns everywhere, which is exactly what Organ 2's
   shared-prefix economics needs.
3. **The hardest envs are the multi-step ones**: data-pipeline (211s) and
   multi-file-refactor (347s) took 4-6x longer than single-file fixes --
   more turns, more receipts, all verified. Environment breadth scales
   measurement surface the way the PI comparison predicted.

## Speculative economics on ox-alpha-free

K=2 measure-only run through the since-deleted `speculate-live.ss` (the
record and its reasoning are in `SPECULATIVE.md`). The raw output lives in
`/tmp/opencode/spec-ox.txt` and nothing under `bench/run/` records these
runs, so the numbers below are not reproducible after a reboot -- unlike
every other measurement on this page, which replays from a store.

Candidate A ran 13 turns, candidate B 5 turns (thinking model: more
reasoning-heavy turns than deepseek's 6-turn fizzbuzz). Within-session
prefix caching confirmed again -- 256-token cache-read blocks recur
throughout. (This line read "256-byte"; the field is cache-read tokens.)

**Cross-candidate finding**: candidate B's first turn showed zero
cache-read. Each speculative world runs its own nom session with its own
store, so compiled requests differ from byte zero (session id, init
timestamp). Provider-side prefix caching keys on exact bytes; different
sessions produce different bytes regardless of semantic similarity.

This means Organ 2's shared-prefix economics require candidates to share
ONE store -- fork/merge inside the record, not across records. That is
DESIGN.md 2a's "fork the state VALUE in memory" rule, and the current
implementation (separate worlds, separate stores) deliberately does not
do it yet. The measurement tells us exactly what that integration buys:
candidate 2..N first-request cost dropping from full-price to cache-read
on every subsequent run.

## Cross-model fold comparison

Same forced-fold geometry (window 32k, source 16k) on data-pipeline:

| model | requests | activated | rejected | failed | task | cost |
|---|---|---|---|---|---|---|
| ox-alpha-free | 10 | **4** | 1 non-reductive | 5 transient | pass | free |
| deepseek-v4-flash | 12 | **7** | 5 | 0 | pass | $0.17 |

(The deepseek columns read `?` until a review pass replayed the store; the
counts were on disk the whole time. Both rows are reproducible: replay
`fold-request` transitions in `bench/run/datapipe-fold.sqlite3` and
`datapipe-fold-ds.sqlite3` and take each fold's final state.)

DeepSeek activates folds more reliably (58% vs 40%) and writes summaries
that fit inside the candidate bound. Ox-alpha's verbose-summary tendency
cost it one non-reductive rejection. Both models completed the task
correctly despite fold pressure -- the protocol absorbs failed candidates
gracefully on either provider.

## Rung 2 — rally (not yet)

External open-source-model benchmarks (SWE-bench-Lite-class or
TerminalBench-class) once the consumer-car phase begins. Open weights
only; no closed-model APIs in the comparison set.
