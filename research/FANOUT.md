# Fan-out: measuring subagent = cache + subtree, live

First live delegation run against deepseek-v4-flash, 2026-08-22. Environment:
`bench/envs/fanout` — three INI deployment variants whose six differing keys
the checker verifies mechanically (`REPORT.txt` must list exactly those keys).
`NOM_SPLIT_THRESHOLD=1500` enables cellular splits on the coding route;
children ride the `research` route. Total drive: 38 s, store verified at 396
events, verification **passed**, independent checker **pass**, settled
**$0.093** for nine provider turns.

## The subtree half — confirmed

One coding parent cell delegated to a `research` child under a typed join
(`join … released`, conserved funding checked at delegation). The store holds
both cells' attempts, receipts, and the join's children/outcomes as ordinary
verified entities: the child is a subtree of one event-sourced tree, not a
side conversation. Parent terminal-reason chains through
`(child-failure …)` semantics when children fail (observed in the failing
runs below), which is how a forest dies honestly.

## The cache half — structurally true, partially billed

Sibling **cell-opening** requests share a byte-identical head:

```
coding  opening request: 21,337 B ┐
                                  ├─ identical head 12,948 B (60% of smaller)
research opening request: 30,844 B┘
```

That head is G ‖ M(memory_head) rendered verbatim — parent history the child
inherits by reference rather than by prose handoff. nom also asserts it
structurally: a research attempt and a coding attempt recorded the *same*
`prefix-key` at matching context state. Divergence begins where the cells'
own tool-bundle suffixes and stimuli begin.

Billing realization lagged structure: **5,504 of 89,014 input tokens (6%)
arrived as cache-reads**. This re-confirms TODO §1e: DeepSeek materializes
its cache ~90 s late, so fast sessions cannot be rewarded for shared bytes
they provably contain. On immediate-explicit-cache providers (Anthropic-
style breakpoints) the same bytes bill at cache rates on first touch. The
recorded hashes make that switch a provider property, not a nom property.

## What the benchmark caught (in one run each)

1. **Thinking-mode pass-back.** The research child died with HTTP 400 —
   "The `reasoning_content` in the thinking mode must be passed back" — the
   exact class TODO §1f pinned from reasonix, except the gate now fires on
   flash too. Fixed presence-conditionally (`864d42e`): the field rides back
   only when the provider emitted it.
2. **Assistant-terminated stimulus.** Inspecting the durable request artifact
   showed the child's conversation *ending* on the parent's delegate node in
   assistant voice. Stimulus segments now speak as user (`545da5b`), matching
   fold-source and tool-result precedent. Both runs before the fixes failed
   at the same 400; the run after passed end-to-end.

The consumer smoke validated plumbing; fan-out validated the thesis and
caught two real defects inside its first live execution — which is what a
benchmark is for.

## Still honest about

The model delegated only a `research` cell this run (no second kind);
synthesis ran as parent turns rather than a dedicated cell. Cache-read
realization is provider-lagged, not structural. And sibling sharing was
measured at the fan-out boundary — deeper trees (children delegating) are
where the O(suffix × N) economics compound, and that wants the frames organ
so candidates can branch without copying worlds.
