# Benchmark: what to measure, against whom, and why this one

TODO.md §2 has said "benchmark capability axes" since 2026-07-31 and never
started, because "success" was not a statement the harness could make. That
changed: verification contracts compute D_α mechanically, `(nom ledger)`
reports verdicts without laundering `unjudged`, and trajectories are
exportable artifacts. This file chooses the first smoke deliberately.

## The competitive field, scanned 2026-08-22

| harness | what it optimizes | how it measures | what it does not measure |
|---|---|---|---|
| Claude Code | interactive coding UX | SWE-bench-style agentic suites, internal | cost/task, crash semantics, replay |
| Codex (OpenAI) | sandboxed autonomy | internal evals + Terminal-Bench-class tasks | durable ledger semantics; cost honesty |
| opencode | open TUI parity with Claude Code | community benchmarks; no published per-task cost | recovery under kill; receipts |
| Cline / Hermes Agent | editor-loop / turn-budgeted loops | pass@1 on coding suites | same gaps |
| Cordis / DeepSeek Harness | plugin composability ("everything is a component") | four years of production chatbots, no public task bench | verifiable task outcomes entirely |
| **Prime Intellect** | **environments as distributable artifacts**: Environments Hub (2,500+), `verifiers` library, prime-rl | **deterministic verifiers over rollouts — reward functions "correct by construction," scored mechanically, no learned judge** | durability across process death; inference-time authority; money |

Prime Intellect is the important neighbor, and not because it competes
directly — it does not build agent harnesses at all. It builds the *scoring
substrate*: an environment is a task dataset plus tools plus reward
functions, shipped as a versioned package, and every rollout is scored by a
deterministic verifier rather than a model's opinion. That is exactly the
methodology SYNTHESIS §3 said nom lacked an object for: their `τ` is our
trajectory, their rubric is our verification contract, their
reward-by-construction is our exit-code oracle. The difference in kind:
PI scores rollouts to train models; nom receipts decisions at inference
under an authority chain, survives SIGKILL, and settles real money to zero
disagreement. A benchmark that borrows PI's methodology while measuring
what only nom provides is the honest one.

## The choice

**`bench/`: a four-environment smoke in the Environments-Hub shape, scored
by nom's own verification contracts, run against a real provider, with one
crash-resume demonstration.**

Each environment is a seeded workspace plus an instruction plus an argv
contract whose exit code is D_α — authored by the environment, never by the
model, which is the PI pattern and SEC-3's lesson in benchmark form.
Reported per environment: verdict (`passed`/`failed` from the verification
entity, `unjudged` impossible here), drive steps, tokens, reserved-vs-
settled micros, wall clock. Reported once per run: store verification after
every drive, and a SIGKILL-mid-task restart that must recover and complete
honestly — the axis TODO §2 calls the differentiator and none of the field
publishes.

What is deliberately excluded: SWE-bench theater (weeks of scaffolding to
measure someone else's axis), LLM-judged quality (a 23%-error sensor is not
D_α), and any comparison table we cannot defend number-for-number. This is
a smoke, not a leaderboard; its job is to prove the architecture end-to-end
with real money on the wire before the prototype organs stack higher.

## Protocol

1. `make build-nom`; the binary must be fresher than every `.sls`.
2. Per environment: seed workspace from `bench/envs/<name>/`, init with
   `NOM_VERIFICATION='(verification-contract (argv … check …))'`,
   `nom send`, `nom drive` under a $0.20 ceiling, then read the verdict,
   cost, and token figures from `nom status` / `nom ledger`.
3. Crash demo: start `needle`, SIGKILL during the first provider call,
   reopen, `nom drive` to completion, `nom verify-store`, require the
   contract to still pass.
4. Everything lands in `research/BENCHMARK-SMOKE.md` — pass or fail,
   numbers verbatim, no rounding in our favor.
