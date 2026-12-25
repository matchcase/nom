# Benchmark smoke — first live numbers (2026-08-22)

Protocol per [`BENCHMARK.md`](BENCHMARK.md). Model: `deepseek-v4-flash`
via the OpenAI-compatible endpoint, prices set at pessimistic over-estimates
($1/M input, $0.10/M cache-read, $2/M output). Budget ceiling $0.20 per
environment; nothing approached it. Every figure below is read from the
store's own ledger after `verify-store` confirmed replay integrity.

## Environments (Environments-Hub shape: seed + instruction + mechanical verifier)

| environment | verdict | checker cross-check | settled | reserved | drive wall |
|---|---|---|---|---|---|
| fizzbuzz   | passed | pass | 32,966 µs ($0.033) | 168,083 µs | 12 s |
| fixcalc    | passed | pass | 33,999 µs ($0.034) | 173,455 µs | 11 s |
| wordcount  | passed | pass | 40,713 µs ($0.041) | 201,623 µs | 12 s |
| needle     | passed | pass | 42,321 µs ($0.042) | 211,250 µs | 14 s |
| **total**  | **4/4** | 4/4 | **$0.150** | $0.754 reserved→released | ~49 s |

`reserved` is what the pessimistic cache-miss reservation held before
settlement released the unused remainder — the two-number gap is the
budget ledger working as designed, and it is published rather than hidden.

## Crash-resume demonstration (`bench/crash-demo.sh needle`)

1. Drive started against the live endpoint; SIGKILL at t≈2 s.
2. Reopen: recovery classified the started-but-unobserved effect
   `in-doubt`, left its await `waiting`, refused to guess. The request sat
   open with verdict `unjudged` — exactly the SYNTHESIS §2 requirement that
   absence not be laundered into a verdict.
3. Operator reconciliation: `nom resolve-effect … succeeded "read-file is
   side-effect-free; current workspace state is authoritative"` — recorded
   with principal and reason.
4. One more drive: model resumed with the reconciled tool result, wrote
   ANSWER.txt, answered. Verification **passed**, store valid at 305
   events.

No field harness publishes an equivalent: this is the TODO §2
differentiator demonstrated end to end with real money exposure honestly
accounted at every step.

## Findings the smoke forced into the open

- **Whole-program compilation is broken under Chez 10.3.0** for freshly
  compiled libraries (`unexpected wpo file object … recompile-info`),
  reproduced with a trivial do-nothing library. The benchmark therefore
  runs `nom-cli.ss` from source via `bench/nom`. Packaging is out of scope
  for the prototype phase, but this is now a recorded defect, not a
  surprise.
- **Route binding pins bite correctly.** An early crash-demo attempt
  resumed with different endpoint/price env vars and was *refused* —
  "live adapter identity does not match immutable route generation." The
  typed reason could name which leg differed; the refusal itself is the
  pinning property doing its job.
- **Harness bugs surface as honest failures, not wrong answers.** The
  first fixcalc run failed because its contract referenced a nonexistent
  `check.py`; the model solved the task *and diagnosed the harness
  discrepancy in its final answer*. The verification entity said failed;
  the checker agreed; the ledger recorded it. Scoring that cannot be
  flattered.
- Canonical contracts require quoted strings for argv programs — bare
  tokens decode as symbols and fail at execution, not at admission. A
  schema-side check would catch this at init; noted for the horizon work.

## What this does not claim

Four environments, one model, one provider, no repetitions. It is a smoke:
proof that the architecture runs end to end with real money on the wire,
mechanical verification in the loop, and durable semantics under kill.
Statistical claims wait on repetitions; capability claims wait on harder
environments. Both are now cheap to add, because the pipeline exists.
