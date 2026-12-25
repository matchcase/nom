# How a mount records a world

Promotion reads the world it lands from a cell's **final receipt world**
(`PROMOTE-AUTHORITY.md` §2). That assumes a cell running in a forked world
can record a world at all. It cannot. This is the question the promotion
tests ran into, and this note answers it before the fix:

*An effect's workspace is a position-bearing workspace. What must a mount
be, for that to be true?*

The answer is forced by what a world already is — **a mount is a git
directory of the source repository, with its own HEAD and index and the
source's object database, and no worktree registration.** Everything below
is either the measurement that forces each clause or the alternative it
rules out.

## 1. The gap, measured

A cell that names a world runs its effects in a mount
(`effect-workspace`, `tools.sls:70`). `world-mount!` (`tools.sls:540`)
materialises the position by `read-tree` into a private index inside the
mount, `checkout-index --prefix` out of it, and deletes that index. A
mounted world is a plain directory. It has no `.git`.

`world-position` (`tools.sls:431`) observes a position by running
`git rev-parse --absolute-git-dir` in the workspace it is given and then
`add -A` against a private index, `write-tree`, and `update-ref
refs/nom/worlds/<oid>`. Every mutating effect passes it the workspace it
ran in — `write-file!` (`tools.sls:1083`), `apply-patch!`
(`tools.sls:1184`), `run-process!` (`tools.sls:1207`). In a mount, nothing
is a repository, so every one of them records:

    (world-unavailable not-a-git-workspace)

Measured against the real executor, a `run-process` effect in a cell whose
world is a captured position, beside the same effect in a cell whose world
is `#f`:

    plain  receipt world: (world "20e50a07feffafe7699bf38ff4027a606f406eaa")
    world  receipt world: (world-unavailable not-a-git-workspace)

The effect *succeeds*. Only the position is missing.

The consequences are downstream and complete:

- `cell-final-receipt-world` reads only `(world OID)` receipts, so it
  returns `#f` for every world-running cell, and `promote` refuses
  `cell-recorded-no-world` for exactly the cells promotion exists to
  promote. Promotion cannot land from a real session no matter how correct
  the rest of it is.
- `apply-patch!` and `git-status!` compute `git-state-digest`
  (`tools.sls:738`) before they act, which requires an observable Git
  state. In a mount they raise; the executor reports
  `indeterminate`/`failed-observation`, so a world cell can neither patch
  nor inspect.

Why no test caught it: the one fixture that ever drove `effect-workspace`
(`state-with-cell-world`, `tools-tests.ss:585`) runs `read-file`, and a
read-only effect records `#f` on purpose, because *did not touch the world*
is a different fact from *could not name it*. The fixture pinned the first
fact and no mutating effect was ever run in a mount.

## 2. The larger hazard: whose repository does a mount discover?

The absence is only half the problem. Git discovers repositories upward,
and `cell-mount-root` is `(session-workspace)-nom-worlds` — a sibling of
the session workspace. If the workspace is itself inside some repository
(a checkout under a monorepo, any project directory under a tracked home),
then the mount is inside that outer repository, and `world-position` on
the mount does not fail. It succeeds, against the wrong object graph.

Measured with the workspace at `outer/project` and a mount at
`outer/project-nom-worlds/cell-x`:

    discovered git dir:  /.../outer/.git        (not the source repo's)
    tree from the mount: top.txt project project-nom-worlds/cell-x/m.txt
    refs/nom/worlds      outer: 1   source: 0

So a git-less mount does not merely fail to record a world where none is
available. Where a repository *is* available it fabricates a position of
that repository, including the mount path itself, and retains the ref in
the wrong object store. The world then names bytes the cell never worked
on — the exact "fabricated position" `WORLD-AUTHORITY.md` §1 rejects a
`world-unavailable` in favour of.

## 3. The mechanism: a gitdir inside the mount, sharing the source

A mount must be a git workspace *of the repository that produced its
world*, without being a registered worktree. That is one gitdir and two
files:

    MOUNT/.git/commondir   the source repository's common git directory
    MOUNT/.git/HEAD        the base tree oid
    MOUNT/.git/index       seeded by read-tree, so status is born clean

and the materialisation runs through the mount itself — `git read-tree
<oid>` then `git checkout-index -a`, with the mount as the workspace —
instead of checking out from the source with `--prefix`.

Measured, on a real repository and then through the real code path:

    rev-parse --absolute-git-dir in mount   MOUNT/.git
    rev-parse --git-common-dir in mount     source .git
    rev-parse --show-toplevel in mount      MOUNT
    git status (fresh)                      clean
    world-position on the mount after a write
        -> (world "a212ccfc...") , differs from base
    world-mount! of that position            mounted
        -> a.txt "two\n", new.txt present
    source git worktree list                 unchanged (no mount)
    .git/worktrees                           absent
    object database                          source (cat-file -e holds)

Each clause is load-bearing:

**`commondir` is what puts objects and refs in the source.** A position
captured in a mount is usable only if the session's object database holds
its tree and `refs/nom/worlds/` retains it — that is what `world-mount!`
reads, what `session-produced-world?` looks up, and what promotion
(`git diff BASE CELL`) reads. It also makes the mount's git identity *the
source*, so the nested-repository hazard of §2 cannot arise.

**`HEAD` is a tree oid, not a commit.** A world has no ancestry, and nom
never writes a commit. A detached HEAD naming the base tree is the honest
encoding: `git status`/`git diff` compare the index to it, `git-state`'s
`rev-parse HEAD^{tree}` resolves, and commands that need a commit
(`git log`, `git commit`) fail rather than inventing history that a world
does not have.

**The index must be seeded.** `read-tree` writes `MOUNT/.git/index`; without
it every file reads as deleted, which poisons `git-state-digest` for every
precondition. The private per-pid capture index (`world-index-path`,
`tools.sls:419`) then lands in `MOUNT/.git/` automatically, where `add -A`
cannot see it and `rm -rf` of the mount removes it — the same property the
session workspace already relies on.

**No registration.** Nothing is added under `.git/worktrees`, no branch is
created, and the source remembers nothing beyond the objects and
`refs/nom/worlds` that `world-position` already writes. `world-unmount!`
(`tools.sls:526`) is still just `rm -rf`, now removing the gitdir with the
checkout. `WORLD-AUTHORITY.md` §5's "no worktree registration, no branch,
nothing for the source repository to remember afterwards" holds exactly.

**`.git` cannot enter a world.** The gitdir is written by `world-mount!`,
never checked out of a tree; git never stages its own gitdir; listings
skip the name (`platform.sls:970`); and nom's path adapters refuse any
component named `.git` (`check-path-component`, `platform.sls:296`), so no
approved `read-file`/`write-file` can address it. The tree-with-`.git/config`
hazard `WORLD-AUTHORITY.md` §3 closed stays closed.

## 4. The alternatives, and what each gets wrong

**`git worktree add` (registered worktree).** This is what the deleted
prototype (`speculate.sls`) did, and it is the harness nom replaces. It
requires a commit-ish to check out, writes `.git/worktrees/<name>` the
source must remember, and cannot be cleaned by `rm -rf` alone — a crashed
process leaves a registration behind. A world is a tree with no commit and
no history, and mounting one must not write anything into the source that a
delete cannot take back. Rejected.

**A `.git` file pointing at the source's `.git`.** Then HEAD and the index
would be the *session's* HEAD and index: `status` would describe the mount
against the session's tree and the session's own staged changes, and `add`
from the mount would stage into the session's index. The identity is wrong
by construction, and the identity is the point.

**`git init` in the mount.** The mount would be a repository, but its own:
objects would land in the mount's object database, where the source cannot
mount them, `session-produced-world?` cannot find them, and promotion
cannot read them — and unmounting would destroy the very blobs a later
mount of the recorded position needs. A world position is a position *in
the repository that produced it*; that is what makes it legal at all
(`WORLD-AUTHORITY.md` §3).

**Threading `GIT_DIR`/`GIT_WORK_TREE` through every observation.** This
would make `world-position` work per call site, and leaves everything else
broken: `run-process` could not run git at all in its own cwd, `git-status`
and `apply-patch` preconditions still raise, and every future effect would
have to remember to re-state the source. The mount-local gitdir fixes all
of them at the one seam that already exists — the workspace is a git
workspace — and keeps `world-position`'s contract unchanged: it reads the
workspace it is given.

**Re-observing the position at promotion time from the mount.**
`PROMOTE-AUTHORITY.md` §2 rules it out: the drive loop may already have
released the mount, and the receipt trail is the audit that every byte the
apply lands came from an approved effect. A target observed live is not
the object the log justifies.

## 5. What the implementation must keep

1. **The common directory, not the per-worktree directory.** Resolve
   `rev-parse --git-common-dir` against the source -- joined to the source
   when git answers relatively -- rather than `--absolute-git-dir`, because
   a session workspace that is itself a linked worktree would otherwise
   share the wrong object store.
2. **Write the gitdir before `read-tree`**, and run both `read-tree` and
   `checkout-index -a` with the mount as the workspace, so the seeded index
   is `MOUNT/.git/index` and no `.nom-mount-index` remains. Failure anywhere
   past `mkdir` still calls `world-unmount!`, which now removes the gitdir
   too.
3. **The capture stays private.** `world-position`'s per-pid index moves
   into `MOUNT/.git/` by itself; no code change is needed there, and the
   capture must not touch the seeded index a precondition reads.
4. **The bound is unaffected.** `.git` is inside a mount; the mount root
   still counts mounts, not their contents.
5. **A process in a world may now run git.** `commondir` gives it the
   source's config and refs. The config is the session's own — a tree
   cannot supply one — and `run-process` is opaque and approval-gated
   exactly as before. This is a consequence to record, not a hole to
   close: a world cell can inspect its own tree with git instead of
   failing, and that is what a position-bearing workspace means.

## 6. The checks that pin it

Written with the fix, each break-tested against the implementation it
names (reverting the gitdir makes all of the position checks fail):

- A mount is a git workspace: `git rev-parse --absolute-git-dir` in it is
  `MOUNT/.git`, and `.nom-mount-index` is gone --
  `and-the-mount-is-a-git-workspace`.
- A clean mount captures back to exactly the position it was made from --
  `a-mount-captures-back-to-the-world-it-holds`.
- A mutating effect in a world records a position whose tree holds the
  write, and the gitdir is not in that tree --
  `a-mutating-effect-in-a-world-records-a-position`,
  `and-the-position-names-the-write`,
  `and-the-gitdir-is-not-in-the-world`.
- `git-status` and `apply-patch` in a world observe instead of raising --
  `git-status-observes-in-a-world`, `patch-observes-in-a-world`.
- A mount inside an outer repository records the *source* repository's
  world, retains the ref there, and registers no worktree in either --
  `a-nested-mount-records-the-inner-repositorys-world`,
  `and-the-ref-lands-in-the-inner-repository`,
  `and-nothing-was-registered-as-a-worktree`.

With those pinned, promotion's target exists: `cell-final-receipt-world`
returns a position for a world-running cell, and the promotion tests
assert a real landing (reducer: 113 checks; tools: 104; architecture,
end to end: 135).
