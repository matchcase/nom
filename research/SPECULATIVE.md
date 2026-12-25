# Speculative continuations: mechanism and first economics

> **Deleted.** `speculate.sls` and its three satellites were removed once
> `THREE-FORKS.md` §2 established that a fork is a position in a durable DAG,
> not an in-process continuation. This document remains as the mechanism and
> economics record of the prototype.

## The primitive

`scheme/nom/speculate.sls` implemented Organ 2a with two continuations doing
two jobs:

- `promote-K` wraps the whole walk; the winder's after-thunk self-guards on
  a keep-mounted flag set only at promotion, so the winning world stays
  mounted for inspection.
- `skip-K` wraps one variant's dynamic-wind; failure unwinds (unmount fires,
  litter gone) and lands at the loop tail, which walks the next variant.
  No progress machinery exists -- the continuation already knows where it
  is, which is the entire point of capturing one instead of writing a
  state machine.

Mount details the tests forced into correctness: `-B` force-resets branches
left behind by removed worktrees; unmount falls back to `worktree prune`
when registration is stale; an already-mounted promoted world is reused
as-is by later walks.

## Integration (`speculate-nom-tests.ss`, offline)

K=2 over a broken calculator: each candidate drives a complete nom session
in-process against its mounted world, scripted provider writes wrong/right
fixes, and each world's own test file decides promotion. All DESIGN.md 2a
assertions hold against real artifacts: promoted world kept with the right
fix, refused world leaves nothing on disk while its store retains the
usage records of its spent turn, promoted session holds exactly one
completed work-request and receipts.

Scripted write-file needed the full contract in script entries: content as
an artifact ref published into that session's store, expected
before-condition as `(sha256 <hex>)`, approvals granted autonomously in
the drive loop.

## First live economics (`speculate-live.ss`, deepseek-v4-flash)

Measure-only mode refuses every candidate so both worlds drive fully;
the question is what the fork costs and saves. fizzbuzz seeded broken;
two candidates ran back to back against the same endpoint.

```
spec-a turns=6   first turn: in=6730 cache-read=0    (cold, wrote cache)
spec-b turns=9   first turn: in=3293 cache-read=256  (prefix served!)
```

Candidate B's OPENING request was answered partly from the provider's
prefix cache despite being a separate session in a separate store --
cross-candidate reuse of G || M_head confirmed at the transport layer,
with no local decision-cache involved. Across both sessions, 10 of 15
turns showed >=256 cache-read tokens; the largest intra-session hit was
1920 tokens on a repeated read-heavy turn.

Limitations, on the record:

- cost-micros is zero throughout because this driver builds routes with
  zero pricing (no NOM_*_MICROS_PER_MILLION plumbed); token counts are
  the evidence, dollars await a priced rerun.
- DeepSeek reports cache granularity at 256-token blocks; finer overlap
  between candidate prefixes is invisible at this resolution.
- Selection was disabled in this run (measure-only); a promoting run
  earlier the same day completed in ONE candidate (attempts=1), which is
  itself the best-case number: selection overhead is zero when the first
  candidate verifies.
