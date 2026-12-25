# What naming a world may do

`THREE-FORKS.md` says the next step is world positions, and ends with the
question that gates it: *a world is a place effects happen, so who may name
one?* This answers it before anything is built, the way `FORK-AUTHORITY.md`
did for the context fork.

The short answer is the same shape as that one, and it is not a coincidence:
**a world point must be a world this session's own log records it producing**,
exactly as a fork point must be a context node the log records existing. What
takes work is that, unlike context nodes, those worlds are not in the log yet.

## 1. nom has world *fingerprints*, not world positions

This is the fact the design turns on, and it is easy to get wrong — I got it
wrong first, and the correction is the reason this section exists.

`apply-patch` is authorized against `(git-tree ,(git-state-digest workspace))`,
and `git-state` looks exhaustive: `HEAD^{tree}`, `status --porcelain`, the
cached diff, the worktree diff, and the untracked content state, all bounded at
16 MiB. It reads like a complete description of the world.

It is not. Every part is reduced to a `sha256-hex` before it is returned — the
tree oid included. What `git-state` yields is a **fingerprint**: enough to
prove the world has not moved since a proposal was made, and not enough to
rebuild it, or even to name the tree it saw. `git-state-digest` then hashes the
whole fingerprint again.

That is exactly right for what it does. A precondition needs to detect change,
not reconstruct history. But it means nom **has no world positions today**, and
a world fork cannot be built on what is already recorded.

## 2. What a world position has to be

Three properties, and the third is the authority one.

1. **Content-addressed.** Two identical worlds have one name.
2. **Materialisable.** Given the name, a mount can be produced. A digest of a
   digest cannot do this; it is a fingerprint's whole purpose not to.
3. **Recorded as produced by this session.** Which is the answer to "who may
   name one".

The form is one tree oid:

```
(world TREE-OID)
```

`git add -A` against a **private index** stages tracked modifications and
untracked files alike, writing every blob into the object database, and
`write-tree` names the result. Mounting is `read-tree` plus
`checkout-index --prefix`. A ref under `refs/nom/worlds/` keeps `git gc` from
reaping it.

**This is a correction.** The first version of this section specified

```
(world TREE-OID INDEX-DIFF-REF WORKTREE-DIFF-REF UNTRACKED-REF)
```

— HEAD's tree plus the two diffs and the untracked state, kept as artifacts in
nom's own store rather than hashed away. It was built and committed before the
flaw was found: **it cannot rebuild a world.** `git diff` does not report
untracked files, and `untracked-content-state` runs `hash-object` *without*
`-w`, which names content without storing it. Nearly every file an agent
creates is untracked until something adds it, so such a position could restore
modifications to files that already existed and nothing else. It was a
fingerprint with a longer name.

The lesson is worth keeping because it is the same one twice: the reason to
distrust `git-state` was that hashing throws away what a position needs, and
the replacement threw away the same thing in a different place.

**What the tree form costs.** The blobs and trees land in the user's object
database, and the retaining ref lands in their ref namespace. That is a side
effect on somebody's repository and it is not free. It stays inside the line
drawn here: objects and a private ref namespace, never a commit and never a
branch — nothing nom writes appears in their history, in `git log`, or on any
branch they use. Where the earlier version put the bytes in nom's own store,
this puts them in git's, which is the price of the untracked half.

**And what it loses.** `add -A` collapses staged and unstaged into one tree, so
a world remembers what the files say and not what was staged. The
index/worktree distinction survives only in `git-state-digest`, which is where
it is load-bearing — a precondition must notice either moving.

## 3. Who may name one — the authority answer

**A world position is legal iff a receipt in this session's log names it as an
`after`, or it is the world the session was initialised at.**

Two reasons this is the right rule and not a conservative one.

**It is the only rule the reducer can enforce.** A reducer must be pure, or
replay is not replay. It cannot shell out to git to ask whether a commit-ish
exists, so a rule of the form "any valid tree oid" is unenforceable where it
matters and would have to be checked at execution time, after the command was
already accepted. "Appears as an `after` in this log" is a lookup — the same
kind of lookup `fork-context` does against `state-entity`.

**It is the only rule that keeps mounting inside the effect discipline.**
`write-file` requires an approval per file. Mounting materialises a whole tree
with none. If a principal may name any tree in the repository, mounting becomes
an unaudited bulk write, and SEC-1 is live again in a new place: a tree carries
its own `.git/config`, and `filter.*.clean` runs under auto-approved
`git-status`. Restricting to worlds this session produced means nothing can
enter a workspace that did not already pass the effect discipline on its way
in. The restriction is not caution about what a principal might do; it is what
stops mounting from being a hole in the model.

The consequence worth stating plainly: **you cannot fork onto an arbitrary
branch of your own repository.** That is a real limitation and it is the right
one — choosing the tree nom works from is `initialize`'s job, where it is
reviewed once and recorded as a session fact, not a per-fork argument.

## 4. What inherits, and what does not

- **Budget, scope, cancellation, verification** — all as `FORK-AUTHORITY.md`
  §1, §3, §4. A world changes where effects land, not who may pay for them or
  how long they may run.
- **Containment does not inherit; it moves.** Every tool resolves against one
  session workspace today, and `workspace-path?` refuses traversal and symlink
  escape relative to it. Per-world, containment must be relative to the cell's
  mount. This is the largest mechanical change in the step and the easiest to
  get subtly wrong: a path check that still closes over the session's workspace
  would pass every test in a single-world session and confine nothing in a
  forked one.
- **Disk does not inherit, because nothing bounds it.** A context fork costs a
  row. A world fork costs a checkout. The session budget is money — `reserved +
  settled + unsettled` against a `session-ceiling` in micros — and there is no
  ceiling of any kind on bytes. Worlds need a mount bound before they need
  anything else, and it belongs with the world, not with the budget: a
  `session-ceiling` denominated in dollars cannot express "at most eight
  mounted trees".

## 5. Promotion is deferred and is not a detail

Moving the session's world to one branch's result is a merge, merges fail, and
a failed merge is a decision. A decision by a principal is a command, and a new
command is a new authority path — the command-algebra horizon says so in as
many words. It is step 2, and nothing in step 1 should quietly imply an answer
to it.

Until then a forked world is inspectable and discardable, which is enough for
the thing `FORK-AUTHORITY.md` §5 identified as missing: two cells forked from
one point can both proceed, because they are writing to different worlds
rather than both holding the same stale precondition on one.

## 6. Order

1. **Receipts record a world, not only a fingerprint.** `git-state` yields its
   observation; the tree oid and the diffs are kept as artifacts; the receipt
   gains a `world`. This is worth doing on its own merits — a receipt that can
   reconstruct the world it produced is better forensics whether or not
   anything ever forks — and it is what makes rule §3 checkable at all.
2. **A mount bound**, before any second world can exist. *(Done, with the
   mount it bounds: `world-mount!` materialises a position at `ROOT/NAME` as a
   git workspace of the source -- a gitdir inside the mount with the source's
   `commondir` and the base tree for `HEAD` -- and no worktree registration,
   no branch, nothing for the source repository to remember.
   `research/MOUNT-CAPTURE.md` is where that had to be worked out: a mount
   that is not a repository cannot record the world its effects leave, which
   promotion needs and `apply-patch`/`git-status` need. `world-unmount!`
   releases one, without which the bound is a cap nothing can recover from
   rather than a bound. A mount name must be a single directory component:
   every path is `ROOT/NAME`, and a name carrying a separator would put a
   checkout — and later an `rm -rf` — outside the root the caller
   nominated.)*
3. **`work-attempt` gains a world**, and containment moves to it. *(Done. The
   field defaults to #f -- the session's workspace -- because that is what
   every cell has had until now. `effect-workspace` is the one function that
   decides where an effect's paths resolve, which had to become nameable
   before it could be moved: everything that needed a workspace called
   `session-workspace` directly, which is exactly the shape of the failure
   this section predicted. A cell that names a world gets a mount named for
   the cell, so its effects all land in one tree and two cells never share
   one. A world only mounts in the repository that produced it, which is the
   authority rule arrived at from the other direction. A terminal cell's mount
   is released as a drive step, one per step, so the bound is a bound rather
   than a cap the ninth cell in a session runs into.)*
4. **`fork` may name one**, validated by §3. *(Done. `(fork-context NODE
   WORLD ...)`, where #f is the session's workspace — what a fork over
   conversation wants and what every fork got before worlds existed.
   `session-produced-world?` is the check, and it is a lookup over receipts
   rather than a git call for the reason §3 gives: a reducer must be pure or
   replay is not replay.)*
5. **Promotion**, as its own command with its own authority.

Nothing after 1 is safe to start until 1 is in the log, because until then
there is no legal world to name but the one the session started in.
