# What promotion may do

`THREE-FORKS.md` §5 names the decision this answers: *promotion is a merge,
merges fail, and there is no honest way to make that automatic; it is a
decision, which means it is a command, which means it is a new entry in the
closed command vocabulary and needs its own authority path.* This file answers
the two questions that gate the command, the way `FORK-AUTHORITY.md` and
`WORLD-AUTHORITY.md` answered theirs before the code that depends on them.

The two questions:

1. What is the merge?
2. When may a cell be promoted?

Both have answers that are forced rather than chosen, and the forcing is the
point of writing this down.

## 1. The merge is a base-checked apply, not a merge

Three mechanisms were candidates.

**Three-way merge** (`git merge-tree`, a merge-base, per-file conflict
markers) is the obvious one and it is unavailable. A world position is a bare
tree oid written by `write-tree` from a private index (`tools.sls`
`world-position`). Trees have no commit objects and no parent pointers; the
ancestry a three-way merge exists to consult is the thing nom deliberately did
not write. `git merge-base` of two world trees is not a question git can
answer, because the answer was never recorded. Inventing ancestry for a merge
is exactly the "writing into the user's history" `WORLD-AUTHORITY.md` §2
ruled out.

**Two-way diff of the two endpoints** (`git diff SESSION_NOW CELL_TREE |
git apply`) is available and wrong. It treats the whole difference as the
cell's work, including any drift the session accumulated after the fork:
promoting the cell silently reverts the session's own later changes. That is
a merge that succeeds by clobbering, which is worse than one that fails.

**The base-checked apply** is the mechanism, and it is what nom's record
already makes checkable. A forked cell's `world` field names the position it
started from (`WORLD-AUTHORITY.md` §3), and every receipt records the world
its effect left (`reducer.sls` receipt field 7). So "the world the cell
forked from" and "the world the cell ended at" are both durable facts in the
log, not things the runtime has to reconstruct. Promotion is then:

> **Require the session's current world to still equal the base the cell
> forked from. If it does, `git diff BASE CELL_FINAL` applies clean by
> construction — because the session side has not moved — and the merge is a
> patch application with no ambiguity. If it does not, the command is refused
> `session-moved`, and the refusal is a fact, not a pile of rejected hunks.**

This is the same shape as the `expected` precondition on `write-file`, one
level up: a mutation authorized against an exact statement of what it
mutates, refused rather than clobbering when the world has moved. The merge
decision a principal makes is never "which hunks win" — it is "does this
branch's outcome replace the world the session was sitting in," asked only
when "the world the session was sitting in" is still that world.

What each refused alternative gets wrong is worth keeping: three-way merge
pretends positions have history, and endpoint diff pretends the session has
none.

## 2. A cell may be promoted only when it is terminal

The other candidate — promote a running cell — fails on three grounds, and
the first is enough.

**A running cell has no world to promote.** Its `world` field names where it
*started*, and its latest receipt world is stale the moment its next effect
lands. The tree a running cell's mount holds is not a recorded position; it
is the mid-state of a computation, and merging it produces a world no receipt
names. `world-datum?` exists precisely to refuse a fingerprint that presents
itself as a position; promotion of a running cell would mint one.

**The world promoted is the cell's final receipt world, read from the object
database — never re-observed from the mount.** A mount is disposable and
`release-one-mount!` will `rm -rf` a terminal cell's mount as an ordinary
drive step; anything that diffs against the mount path races it. The durable
thing is the tree, retained under `refs/nom/worlds/<oid>`, and the merge reads
that. The mount need not still exist; the position does.

**A promoted cell is finished.** Promotion is a decision about an *outcome* —
"this branch won" — and only a terminal cell has one. If a running cell could
be promoted, it would go on writing into a tree the session has already taken
the result of, and every later receipt would record a position derived from a
world the session no longer matches. Requiring the terminal state is what
keeps "the branch" and "the thing being merged" the same object. The existing
release path then reclaims the mount as it would for any terminal cell; no new
lifecycle.

Forks *of* the promoted cell's world are unaffected: the final world remains
a position the session produced, and `session-produced-world?` still answers
yes for it.

## 3. Authority

The rules a reducer can check purely, and therefore the rules that exist:

- **`principal?`.** Promotion is a principal decision. It is the reconciliation
  of two worlds that both succeeded, and there is no honest automatic form of
  it — `THREE-FORKS.md` §5.
- **The cell exists, is a `work-attempt`, and carries a world.** Promoting a
  cell that ran in the session's own workspace is a no-op dressed as a merge,
  and the command should say so rather than do it.
- **The cell is terminal** — §2.
- **The cell's final world is a position this session's log records** — the
  same `session-produced-world?` lookup `fork-context` makes, applied to the
  world the merge will read. This is what keeps the bulk write inside the
  effect discipline: every byte the apply lands was put in that tree by an
  approved effect of the cell, and the receipt trail is the audit of that.

One rule is **not** the reducer's, and the separation is the design: *the
session's current world still equals the base* cannot be checked in the
reducer, because the reducer is pure and "the session's current world" is a
git observation. So the command is an **obligation**, not a synchronous
transition: `promote` validates what is durable, creates a `promotion` entity
and a `run-promotion` obligation, and the runtime drive step that picks it up
observes the session workspace, enforces the base-equality precondition, and
either applies the diff or reports the refusal. That is the shape
`validate-fold-candidate` already has — a principal decision whose execution
needs a runtime observation, delivered back through `deliver` — and the
command-algebra horizon's "a new authority path that needs its own validation
and audit trail" is satisfied by the entity: the promotion is a recorded fact
with a recorded outcome, whether it lands or not.

## 4. What promotion is not

- **Not a git operation on the session's history.** The apply touches the
  worktree and, through the next `world-position` capture, the object database.
  No commit, no branch, no ref the user did not already have — the same
  discipline `world-position` keeps.
- **Not the end of the world's retention.** `refs/nom/worlds/<oid>` keeps the
  promoted tree collectable-or-not on the existing rule; promotion changes
  where effects land, not what the log retains.
- **Not automatic.** A cell that completes in a forked world stays a forked
  world until a principal says otherwise. That is the whole of the command's
  reason to exist.

## 5. The hazard list, restated as constraints

From the review that preceded this note, each with where the implementation
must respect it:

1. **Read from the object database, never the mount** — the drive loop may
   release the mount between acceptance and execution (§2).
2. **The apply writes the worktree directly, not through an index.** The
   first implementation seeded a scratch index with `read-tree` and applied
   with `--index`; a `read-tree`-seeded index carries no stat cache, so
   `git apply --index` refuses every file with "does not match index". The
   apply now diffs the two trees from the object database and runs
   `git apply` against the worktree alone: no scratch index to leak into a
   capture, and the staged/unstaged split is not restored (item 5). The next
   `world-position` capture records the result.
3. **No extra mount slot** — diff the two tree oids directly (`git diff BASE
   CELL` needs no checkout); do not materialise the cell tree into the bounded
   mount root.
4. **Per-pid world index** — the base-equality observation runs in the current
   process's index, as `world-position` does; a receipt's world is not
   re-derivable by another process from that index.
5. **`add -A` collapse is preserved** — promotion restores file contents, not
   the session's staged/unstaged distinction, and the receipt should say so.
6. **The bulk write is justified by the trail, not exempted from it** — the
   merge lands bytes that were each written by an approved effect of the
   promoted cell, and the per-effect receipt worlds are that audit. Promotion
   does not get the hole `WORLD-AUTHORITY.md` §3 closed for mounts; it gets
   the same closure, one level up.
