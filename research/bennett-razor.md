# Bennett, "The Optimal Choice of Hypothesis Is the Weakest, Not the Shortest" (arXiv:2301.12987)

**Source:** full PDF read (10pp). This note fixes the *precise* statements,
because nom's own documents paraphrase them and two of the paraphrases are
load-bearing for design decisions.

## The formalism, exactly

**Definition 1 (environment).** A set `Φ` of *states*, one singled out as the
present state. A *declarative program* is `f : Φ → {true,false}`; `P` is the set
of all of them.

**Definition 2 (implementable language).** A *vocabulary* is a finite `v ⊂ P`.
The language it implements is

    L_v = { l ⊆ v : ∃φ ∈ Φ (∀p ∈ l : p(φ) = true) }

Elements of `L_v` are *statements*. The **extension** of `a ∈ L_v` is
`Z_a = { b ∈ L_v : a ⊆ b }`. For a set, `Z_A = ⋃_{a∈A} Z_a`.

Note the direction: `Z_a` is the set of statements that *contain* `a`, i.e. the
decisions `a` permits. A statement asserting more has a smaller extension.

**Definition 3 (v-task).** `α = ⟨S_α, D_α, M_α⟩` where `S_α ⊂ L_v` are
*situations*, `Z_{S_α}` are *decisions*, `D_α = {z ∈ Z_{S_α} : z is correct}`,
and

    M_α = { l ∈ L_v : Z_{S_α} ∩ Z_l = D_α }

**This is the constraint, and it is an equality, not a containment.** A model
must permit *exactly* the correct decisions on the observed situations — no
more and no less. Weakness is then maximised *within* `M_α`.

**Definition 4 (probability).** "We assume a uniform distribution over `Γ_v`."

**Definition 6 (child and parent).** `α ⊏ ω` iff `S_α ⊂ S_ω` and `D_α ⊆ D_ω`.

**Definition 7 (proxy).** `q_v : L_v → ℕ`. Weakness is `q_v(l) = |Z_l|`;
description length is `q_v(l) = 1/|l|`.

**Definition 8 (induction).** Given `α ⊏ ω` and `q_v`, compute
`h ∈ argmax_{m ∈ M_α} q_v(m)`; generalisation is `h ∈ M_ω`.

## The results, exactly

**Proposition 1 (sufficiency).** The probability of generalising is

    p(h ∈ M_ω | h ∈ M_α, α ⊏ ω) = 2^{|Z̄_{S_α} ∩ Z_h|} / 2^{|Z̄_{S_α}|}

maximised when `|Z_h|` is maximised.

**Proposition 2 (necessity).** Generalisation is *possible* only if
`|Z_h| ≥ |D_ω|`; the probability of that is maximised by maximising `|Z_h|`.

**Proposition 3.** Description length is neither necessary nor sufficient, by
explicit counterexample (`M_α = {{z}, {j,k}}`: weakness picks `{j,k}`, MDL picks
`{z}`).

**Experiments.** 8-bit binary addition/multiplication. Generalisation rate for
the weakest model was 110–500% of MDL's; extent 103–156%.

## Three things nom's documents get subtly wrong or omit

### 1. The empty hypothesis is not a bug in the argument — Bennett names it

`ARCHITECTURE.md` argues that unconstrained weakness "selects the empty
hypothesis (a bare evaluator and a disk)" and therefore needs an admissibility
constraint bolted on. That repair is right in spirit but the diagnosis is off.

Bennett's Remark 1 gives the no-information prior `p = 2^{|Z_h|}/2^{|L_v|}` and
footnote 10 says outright: this "is maximised when `h = ∅`, because the optimal
hypothesis given no information is to assume nothing (you've no sequence to
predict, so why make assertions that might contradict the environment?)."

So the degeneracy is a **correct** consequence *of having observed nothing*. The
constraint that rules it out is not external: it is `M_α`'s equality condition
in Definition 3. `h = ∅` has `Z_∅ = L_v`, so `Z_{S_α} ∩ Z_∅ = Z_{S_α}`, which
equals `D_α` only when every decision is correct — i.e. only for a task that
demands nothing.

**Consequence for nom:** admissibility is not a bolt-on to the razor, it *is*
the razor's `M_α`. "The weakest harness that still models the observed task"
already excludes the bare evaluator, provided the observed task is stated with
enough situations to be non-trivial. The real risk is not degeneracy; it is
**writing down too few situations** — an `S_α` so thin that the empty harness is
genuinely admissible. AGENT.md's six properties are best read as *situations*,
not as a separate constraint layer.

### 2. Weakness is a property of extension, never of form

> "Weakness should not be conflated with Ockham's Razor. A simple statement need
> not be weak, for example 'all things are blue crabs'. Likewise, a complex
> utterance can assert nothing. **Weakness is a consequence of extension, not
> form.**"

**Consequence for nom:** line counts, module counts and grep counts are *not*
evidence about weakness. Deleting the fold subsystem is not justified by "it is
2,000 lines"; it is justified by *what it forbids* — a fold-bearing harness
cannot express a route whose prompt is a retrieval, a recency window, or a human
transcript, because the compaction pre-pass owns the lineage. `ARCHITECTURE.md`
already separates "small" from "weak"; the BONE-cluster argument in `CRITIQUE.md`
§5 ("six of six defects lived in fold machinery") is a *defect-density* argument,
which is good engineering evidence and bad razor evidence. Both should be kept,
labelled correctly.

### 3. The Apperception lesson has a second half that nom has never recorded

nom's docs quote the first half — the engine generalises because a tailored
vocabulary makes only universally quantified (hence weak) formulae expressible.
The sentence immediately after is the one that matters for a harness:

> "Obviously this can work well, but **only for the subset of possible tasks that
> the vocabulary is able to describe in this way (anything else will not be able
> to be represented as a universally quantified rule, and so will not be
> represented at all)**."

**Consequence for nom:** every vocabulary choice silently deletes a region of
task space, and *the deletion is invisible from inside the vocabulary*. A tool
schema that cannot express "ask a human" does not handle that case badly — the
case does not exist. `known-selections` is a vocabulary: a task whose right
prompt is not full-history / recent / retrieval / summarized is not badly served,
it is unrepresentable.

This gives a design obligation nom does not currently discharge:
**a strong vocabulary must publish its own horizon.** Whenever nom fixes a
vocabulary, it should record what became inexpressible, so the deletion is a
decision on the record rather than a blind spot. See `SYNTHESIS.md` §4.

## Quotable

> **Bennett's Razor: Explanations should be no more specific than necessary.**
> (fn. 13: "A less specific statement contradicts fewer possibilities. Of all
> hypotheses sufficient to explain what we perceive, the least specific is most
> likely.")
