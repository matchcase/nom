# LLM-as-a-Verifier: A General-Purpose Verification Framework (arXiv:2607.05391)

`github.com/llm-as-a-verifier/llm-as-a-verifier`; plugin `TurboAgent`.

## The mechanism

Score an entire agent **trajectory** `τ` for task `x`. The move is to stop
extracting a discrete score token and instead take the expectation over the
score-token distribution:

    R(x,τ) = (1/CK) · Σ_c Σ_k Σ_g  p_θ(v_g | x, c, τ) · φ(v_g)          (3.1)

- `C` — number of criteria, `K` — repeated verifications, `G` — score-token
  granularity (`G = 20`, a 1–20 integer scale in `<score_A>` tags),
  `φ` maps a token to a scalar. Normalised to `[0,1]`.
- Pairwise preference by Bradley–Terry:
  `P(τ_i ≻ τ_j | x) = σ(R(x,τ_i) − R(x,τ_j))`                            (3.2)

**Criteria decomposition** is manual and domain-specific. For coding, three:
*specification* (does the trajectory satisfy all requirements), *output* (does
the final output match the expected form), *errors* (is the trajectory free of
failure signals). Combined by plain averaging. Ablation: any single criterion
gets 75.2–76.4% on Terminal-Bench V2; the ensemble 78.3%.

**Calibration.** SNR(G) = `E[s_c − s_i] / √Var(s_c − s_i)` rises 0.775 (G=1) →
0.799 (G=20). Discrete judges tie 27% of the time on Terminal-Bench; the
continuous score does not. Variance falls as `O(1/K)` but with diminishing
returns from correlated bias.

## Three applications

1. **Test-time scaling** — *Probabilistic Pivot Tournament*: ring pass over a
   random Hamiltonian cycle (cancels positional bias), pick top-`k` pivots,
   then pivot rounds. `O(N²) → O(Nk²)`.
2. **Progress tracking** — *Value-Order Correlation* (VOC): Spearman correlation
   between step index and verifier score. "Consistently increasing scores on
   successful rollouts while remaining largely flat on trajectories that stall."
   VOC 0.966 on RoboRewardBench (RoboReward-8B 0.877, Robometer-4B 0.780).
3. **RL** — off-policy dense shaping `r_t = r_t^env + λρ_t` (~1.8× sample
   efficiency on LIBERO); on-policy GRPO reasoning reward (~1.1× on MATH).

## Numbers

| Benchmark | LaaV | Pass@1 | Oracle |
|---|---|---|---|
| Terminal-Bench V2 | **86.5** | 83.1 | 92.1 |
| SWE-Bench Verified | **78.2** | 76.1 | 84.4 |
| RoboRewardBench | **87.4** (pref. acc.) | — | — |
| MedAgentBench | **73.3** | 70.2 | 75.0 |

Training-free, plug-and-play: identical prompt structure and hyperparameters
(`G=20, K=8`, three criteria) across coding, robotics and medicine.

## Stated limits

- Needs token-level logprobs (Appendix B.6 gives a two-stage workaround for
  frontier models without them).
- The worked query-optimize case study: even at `G=20` the correct trajectory
  ranks higher in only **77/100** repetitions — a 23% error rate on one task.
- No adversarial-robustness or systematic-bias analysis.

## Why this matters to nom, precisely

**1. It is the `r(τ,x)` Meta-Harness needs, and it needs no training.** The two
papers compose: Meta-Harness wants a reward over trajectories; LaaV supplies one
from a frontier model with no fine-tuning. Together they close the loop that nom
is one component short of.

**2. nom's trajectory is a strictly better `τ` than anyone else's.** LaaV scores
a transcript. nom's trajectory is an *event log*: causally ordered, receipted,
byte-replayable, with every tool proposal, validation outcome, effect receipt and
reconciliation recorded separately from the model's prose. Every one of LaaV's
three coding criteria maps onto structure nom already has and other harnesses
have to *infer from text*:

  | LaaV criterion | inferred from text elsewhere | already structured in nom |
  |---|---|---|
  | specification | reread the prompt | the frame + route + stimulus artifact |
  | output | parse the final message | the terminal artifact and its kind |
  | errors | grep for tracebacks | receipts, refusals, `driver-error`, budget events |

  So nom can compute a *cheaper and better-conditioned* verifier score than a
  transcript-scoring harness, and can do it **offline on a replay** rather than
  live.

**3. It gives nom a progress signal it currently cannot express.** `ASSUMPTIONS.md`
A7 ("that work terminates with an answer") is exactly the assumption VOC
dissolves: a stalled trajectory is *flat*, not *unfinished*. A harness that can
see flatness can stop, branch, or escalate; nom today can only run out of budget.

**4. The razor reading is favourable but narrow.** A verifier score is a *weak*
artifact: it permits every downstream use (ranking, stopping, shaping, nothing)
and forbids none. Adding a *policy* that acts on the score would be specific;
adding the *score* is not. So: compute and record; do not yet decide.

**5. The 23% error rate is the honest caveat.** A verifier is a noisy sensor.
Anything nom builds on it must treat the score as *evidence recorded*, never as
*authority exercised* — which is precisely nom's existing separation between a
receipt and a decision.
