# Competitive gaps: what their score engines have that nom does not

Written 2026-08-22, after the first live smoke
([`BENCHMARK-SMOKE.md`](BENCHMARK-SMOKE.md)) and in answer to the question:
what do Prime Intellect, DeepSeek Harness, Meta-Harness and LLM-as-a-Verifier
have that lets them post high scores on important benchmarks, that nom does
not yet? Each rival is reduced to its score engine, then mapped to the organ
that closes the gap. Inspiration is taken where the substrate admits it.

## Today's empirics first — nine live sessions, verbatim

All deepseek-v4-flash, mechanical verdicts, stores verified after every run:

| session | reserved | settled | verdict |
|---|---|---|---|
| fizzbuzz | 168,083 µs | 32,966 µs | passed |
| fixcalc | 173,455 µs | 33,999 µs | passed |
| wordcount | 201,623 µs | 40,713 µs | passed |
| needle | 211,250 µs | 42,321 µs | passed |
| passk-fizzbuzz | 132,631 µs | 22,607 µs | passed |
| passk-fixcalc | 173,248 µs | 31,336 µs | passed |
| passk-wordcount | 198,822 µs | 37,278 µs | passed |
| passk-roman (exhaustive 1–3999 both directions + malformed rejection) | 177,128 µs | 37,193 µs | passed |
| crash-needle (SIGKILL → in-doubt → reconcile → complete) | 220,209 µs | 43,462 µs | passed |

**Grand total: $0.322 settled for nine end-to-end agentic sessions.**
Every environment resolved at **pass@1** — including the exhaustive Roman
round-trip suite. Two honest readings: v4-flash is strong on this task
class, so selection economics were *not* exercised live; and per-task cost
varies ±40% between identical setups ($0.033 vs $0.045 on fizzbuzz),
which is exactly the variance a selection mechanism exists to buy down.
`bench/pass-at-k.sh` now exists and works; it went dormant because the
model outgrew the tasks, not because the mechanism failed.

## The four score engines, anatomized

**Prime Intellect — breadth × verification volume.** 2,500+ environments as
installable artifacts, each pairing ground truth with a deterministic
reward function; INTELLECT-3's benchmark scores are *trained in* by running
the loop at scale. What nom lacks: environment count, and the training-side
half of the loop entirely.

**DeepSeek / Cordis — co-training + hot-swap.** The models are RL-trained
against the harness conventions they ship; Cordis makes the loop itself a
plugin so harness variants are an afternoon's work. Nom runs a generic
openai-chat adapter with text-fenced history — the model operates
*out-of-distribution* on our wire (see TODO §1f: we never emit native
tool_calls turns). That mismatch alone plausibly costs more points than
every remaining feature combined.

**Meta-Harness — search over harness designs.** H\* = argmax_H E[r(τ,x)],
executed by a proposer reading raw traces, scores and failures from prior
candidates: a measured 6× gap from harness choice alone. Nom's event log is
a strictly better version of their filesystem substrate — receipted,
byte-replayable, causally ordered — and nothing consumes it.

**LLM-as-a-Verifier — selection over candidates.** Best-of-N tournaments by
verifier score; the headline deltas (86.5 vs 83.1) are selection, not
generation. Nom runs one drive per task and accepts whatever verdict falls
out.

## Gap → organ mapping

| their engine | nom's existing seam | missing organ |
|---|---|---|
| PI rubric/verifier | verification contracts, exit-code D_α, ledger verdicts (`passed 1` ×9 today) | none — proven live |
| PI environment breadth | `bench/envs` shape ≈ theirs (seed+instruction+contract) | mass-authoring pipeline; import/export format |
| LaaV best-of-N | independent drives + mechanical verdicts + decision cache | **selection actuator** — shipped today as `bench/pass-at-k.sh`; dormant until difficulty rises |
| shared-prefix resampling economics | prefix-keys recorded per attempt (§17.5); decision-cache serves identical request artifacts free | **speculative frames** (PROTOTYPE.md organ 2): candidates as subtrees over one cached prefix — N×suffix instead of N×full-context |
| Meta-Harness proposer | event log strictly better than their trace filesystem; selections/routes/coeffects already a parameterized space | trajectory export shaped for a proposer; an outer loop consuming recorded verdicts |
| native-format co-training | logical layer is provider-independent by construction (§1.8) | physical serialization emitting in-distribution tool_calls/history |

## The strategic claim, stated once

The subagent = cache + subtree thesis is not adjacent to these rivals' score
engines — it is the actuator they lack. Selection over candidates is how
every one of them converts compute into points, and selection is bounded by
resampling cost. Their costs are O(full context × N); ours are designed to
be O(suffix × N) over one cached prefix, with candidates as durable
subtrees that survive process death and reconcile money honestly when
killed. Frames turn that design into machinery; until then, pass@k is the
honest stopgap and the decision cache its discount coupon.

Priority order follows cost-per-point: (1) native tool_calls wire format —
co-distribution with every RL-trained model is the cheapest large delta;
(2) frames — makes selection structurally cheap and unique to us; (3)
environment breadth via an authoring pipeline; (4) expose trajectories to a
proposer loop and let Meta-Harness happen to nom deliberately.

No difficulty was manufactured to make selection look useful: all five
environments resolve at k=1 and the document says so. Difficulty will come
from harder task classes — long-horizon refactors, multi-file coordination —
where k > 1 is routine, and from breadth, not from gamed checkers.
