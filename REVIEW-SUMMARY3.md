# Review of SUMMARY3.md

## Findings

### HIGH

**1. Lines 19–20: cascade and error mending described as "implemented" — they were pre-existing mechanisms that were FIXED.**
The table header says "Six organs from PROTOTYPE.md implemented as working mechanisms." Cascade invalidation and error mending existed before this session. What happened was: the review found cascade was silently non-functional (wrong predicate logic) and mending misclassified reconciled successes. Those are fixes to broken code, not implementations of new code. Conflating them with genuinely new builds (gate, human-oracle, speculative-cell) inflates the session's creative output and hides the fact that two shipped features were dead on arrival.

Rewrite: split the table into "built" and "repaired" sections, or change the verb per row.

**2. Line 22: "eleven vocabulary horizons with tripwires" — count unverifiable and likely wrong.**
Vocabulary-tests pins ten horizon-check calls (known-selections, tool-vocabulary, entity-kind, step-kind, selection-requirements, provider-consumer-kind, await-target, command-algebra, containment-class, oracle-kind). If fold-tool's bound assertion counts as an eleventh tripwire, say so explicitly. As written, a reader cannot audit this number.

### MEDIUM

**3. Line 5: "rivals ... cheat by not having an authority model" — editorializing.**
Opencode has a permission system. DeepSeek Harness has append-only event logs and workspace boundaries. Prime Agent has daemon-backed isolation warnings. The difference from nom is degree of formalization (typed receipts vs. ad-hoc logs), not presence vs. absence. "Cheat" implies bad faith; "don't formalize" is the defensible claim.

**4. Line 26: "Three strict subagent reviews" — there were more.**
First round: three parallel agents. Second round: two agents plus a regeneration agent for truncated findings. Third pass on the CLI wiring: two more agents. Total across the session: at least seven reviewer invocations. "Three" undersells the depth and hides that the process was iterated when results were insufficient.

**5. Line 31: compresses findings from two separate review passes without distinguishing them.**
The first pass found provenance-stale?, oracle-registry, command-census, and map-order FIFO. The second pass found registry integrity on the authority path, answer attachment bounds, record-assessment tightening, speculate cell safety, and speculate-live argv hygiene. Merging them into one bullet obscures which issues required a second look to catch.

**6. Missing: three environments were CREATED this session.**
multi-file-refactor, implement-from-spec, and data-pipeline did not exist before. They appear in the race results as if they were always there. Their creation is part of the session's output and affects the breadth claim.

**7. Missing: scheme/speculate-live.ss and scheme/fold-tool-tests.ss are new files.**
The speculative economics measurement and the fold-tool regression suite are deliverables, not just activities. Neither appears in any file listing.

**8. Line 121: "Tree clean at bfa14be" — stale by one commit.**
SUMMARY3.md itself was committed after bfa14be (at c5a7704). The statement is technically false: the tree was dirty when this file was written. Either omit the hash or update it.

**9. Lines 91–99: "Key patterns identified for adoption" — none have been adopted.**
The section reads as if adoption is underway. It isn't. These are observations from a single reading session. Say "identified" and leave it, or list concrete next actions with file targets.

### LOW

**10. Line 37: "under a second" — true for smoke.ss alone, not for `make smoke`.**
`make smoke` runs four programs sequentially. Each is fast, but total wall time includes three interpreter startups. Measured: ~4 seconds. Not a lie, but imprecise.

**11. Organ table omits VOC and decision-cache despite building both.**
These are listed in the prose below the table ("Plus:") but they are the same class of work as the tabled items. Either add rows or explain why they're categorized differently.

**12. Phase numbering implies strict chronology.**
Phase 2 (reviews) overlapped Phases 3–6. Reviews ran while organs were still being built and while races were running. A reader would conclude reviews came second; they were concurrent throughout.

**13. Line 33: skill file path is outside the repo.**
`~/.config/opencode/skills/scheme-quality/SKILL.md` won't survive a clone. Mention it's external, or copy it into `.opencode/skills/` inside the repo.

## Verified accurate (no action)

- Ox-alpha race times match recorded outputs
- Fold soak numbers (12 requests / 7 activated / $0.17 for deepseek) match store queries
- Speculative cross-candidate finding (zero cache-read on B's first turn) correctly reported
- Assessment/VOC pipeline description matches implementation
- Reference harness retry/backoff constants match source code
- Honest-assessment caveats are genuine and appropriately scoped
- Backbone suite count (~30) and check count (~1550) approximately correct
