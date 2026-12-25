# DeepSeek Harness / Cordis — "A Programming Paradigm for Spatiotemporal Composability"

Shi, Zhang, Cui — Peking University + DeepSeek-AI, preprint 13 Aug 2026
(`github.com/cordiverse/paper`). Implementation: Cordis, the plugin kernel
under `github.com/deepseek-ai/deepseek-harness` ("Everything is a Plugin").
Cordis's design has run the Koishi chatbot framework for four years with 4,000+
community plugins in production.

**This is the closest thing to nom that exists in public.**

## The formalism

### Revertible effects

Impurity is made explicit: any impure `f` becomes `f : Γ × X → Γ × Y`. The
effect context pairs state with an accumulated inverse:

    ∂Γ := Γ × 𝔉_Γ

where `𝔉_Γ` is a subgroup of symmetric permutations (the reversible ops).
Tracking composes inverses in reverse:

    track_Γ : (Γ → Γ) → ∂Γ → ∂Γ
    track_Γ(f) = (γ, φ) ↦ (f(γ), φ ∘ f⁻¹)

    recover_Γ : (γ, φ) ↦ (φ(γ), id_Γ)

Unwinding is LIFO by construction.

### Reactive coeffects

A coeffect context is a partial map from keys to contextual values:

    Σ := (k : K) → 𝒱_k        satisfaction:  σ ⊨ d := ∀k ∈ d. k ∈ dom(σ)

State transitions are classified **activating** (unsatisfied → satisfied),
**deactivating**, or **neutral**, and components are notified accordingly.

### Component

    component := 𝔇_Γ × ℰ_Γ        (coeffect spec × effect function)

Lifecycle is a two-state machine: **ACTIVE** iff effects applied *and*
`σ ⊨ d`; **INACTIVE** otherwise. `RELOAD` runs the effect function; `UNLOAD`
applies the accumulated inverse. Composition is effect iteration at *step
boundaries*, with LIFO reversal.

### The two axes

- **Temporal composability** — "in removing components, completely and safely
  undo modifications to shared environment." Requires tracking resource
  allocation, event registration and state mutation with *ordered* recovery.
- **Spatial composability** — "components declare, discover, resolve
  dependencies structurally and verifiably." Manages dependency topology and
  coordinates lifecycle in response to changes.

Presented as **orthogonal** dimensions extending algebraic composition beyond
static lexical scope. Metatheory: `track_Γ` preserves composition; effect
operations form a calculus supporting multi-step execution; **epoch mechanisms
(state hashing/checksums) prevent binding to stale dependencies** — a fast
replacement aborts a mid-transition and rolls back.

## The engineering surface (Cordis)

Five ideas, from the primer:

1. **Plugins are services.** A function with optional `inject` and `apply(ctx)`,
   or a `Service` subclass.
2. **Context is the service repository.** Stable keys — `ctx.tools`, `ctx.llm`,
   `ctx.sessions`. Plugins discover by key, never import each other.
3. **`inject` declares dependencies** — the coeffect spec. "A plugin that names
   required services waits until those services exist, so load order is
   expressed through service requirements rather than manual boot sequencing."
4. **Typed events**, four dispatch modes: `emit` (fire-and-forget, registration
   order), `waterfall` (around-middleware; listeners get `(...args, next)`,
   return without `next()` to short-circuit), `parallel`, `serial`.
5. **Reversible effects.** Prompt sections, tool schemas, adapters, providers and
   listeners install via `ctx.effect()` / `ctx.on()`. "Every registration should
   have a disposer."

In DeepSeek Harness, *everything* is such a plugin: models, tools, skills,
sessions, sandboxes, storage, the UI — **and the agent loop itself**.

## The comparison to nom, stated fairly

nom and Cordis discovered the same primitive from opposite ends.

| | nom | Cordis / DeepSeek Harness |
|---|---|---|
| Revertible effects over the **world** | yes — receipts, compensation, reconciliation, optimistic-concurrency authority | not the focus; disposers are process-local |
| Revertible effects over the **harness's own structure** | **no** — routes, policies, tools, selections are fixed at build/config time | yes — `track_Γ`, LIFO unload, HMR |
| Durability across process death | **yes** — SQLite event log, byte-deterministic replay, single-writer lease | **no** — in-process; Koishi restarts lose the context |
| Typed authority before execution | yes — validated proposals under a principal | schemas registered by plugins; no authority model |
| Dependency declaration | implicit, in library import order (`build-nom.ss`) | explicit `inject`, resolved reactively with epoch checks |
| The agent loop | a distinguished subsystem (`runtime.sls`) | a plugin like any other |

Two findings fall out, and they are not symmetric.

### Finding 1 — Cordis is the public, four-year-validated instance of nom's own A2

`ASSUMPTIONS.md` A2 says nom's sharpest structural error is that *the provider
is a subsystem rather than an effect*, and that the weaker structure is "deciding
is an effect; `provider.sls` collapses into an adapter." Cordis went further and
made *the loop itself* a plugin, and the result shipped with 4,000 plugins
against it.

This is the strongest available external evidence for A2, and it upgrades A2's
status: it is no longer a speculative weakening nom might attempt, it is a
structure a competitor is already shipping. Under Bennett, nom's current shape —
`provider`, `runtime`, `tools`, `context` as *categorically distinct
subsystems* — is more specific than necessary, and the extension it forbids is
concrete: nom cannot answer a model call with a human, a cache, a fixture, or a
second nom, because deciding is not an effect.

### Finding 2 — nom holds the half Cordis does not, and should not trade it away

Cordis's inverses live in a process. `φ` is a closure; when the process dies, so
does the ability to unwind. nom's inverse is a *durable receipted event*, which
is why nom can reconcile an in-doubt provider call across a crash and Cordis
cannot. Bennett cuts both ways here: durability is a *specific* commitment, but
it is one that is admissible-and-required (it is in AGENT.md's properties), so it
survives the razor while "the provider is special" does not.

The synthesis is stated in `SYNTHESIS.md` §3: nom should adopt Cordis's
**coeffect discipline** (declare what a component needs; activate only when
satisfied; deactivate on withdrawal) without adopting Cordis's **in-process
inverse**, because nom already has a better inverse.

## The naming trap

`track_Γ(f) = (γ,φ) ↦ (f(γ), φ ∘ f⁻¹)` composes the *new* inverse on the
*inside*, so `φ` unwinds LIFO. nom's reducer replays FIFO and derives state
forward. These are not in conflict — forward replay and reverse unwind are dual
— but any nom mechanism that borrows the coeffect idea must not borrow the
unwind direction by accident; nom's "undo" is *re-derivation from a prefix*, not
inverse application.
