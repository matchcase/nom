# What a fold carries about files

A fold replaces a run of context nodes with a model-written summary. The
nodes it covers stay in the store and stay addressable, but they leave the
rendered view -- so after a fold the model no longer sees the tool results
that named the files it read and the files it changed. prime-agent's
compaction closes exactly this gap: it tracks `readFiles` and
`modifiedFiles`, accumulates them across repeated compactions, and appends
them to the summary it writes. This is the same move, sized to what nom
already has.

## 1. The gap

The summary text is the model's. It is told (in `fold-protocol-prompt`) to
"preserve ... provenance", and it may or may not name the files. A fold that
drops the only node saying "read `src/foo.ts`" leaves the model to
rediscover it -- the same file, at the same cost, on the next turn. The
information exists and is exact; it is simply no longer in the view.

## 2. What nom already has that prime-agent parses for

prime-agent extracts file operations from the tool calls in the messages it
is summarizing. nom does not have to: every effect carries a validated
`footprint` (`policy.sls`), "the validated, tool-independent statement of
which paths an operation touches", with `reads` and `writes` separated. It
is the same field the dotfile escalation keys on, and it is attached to the
effect-attempt the tool-result node is authored by. So the file set is a
read of existing, validated data -- not a parse of tool arguments, and not a
per-tool argument schema that a new tool would fall outside of.

## 3. Where the set comes from, and why nothing new is stored

The set for a fold is computed from the source:

- a node authored by an effect-attempt contributes that effect's `reads` to
  the read set and its `writes` to the modified set;
- a summary node in the source contributes the union of the sets of the
  nodes it covered, which are named in its `provenance`.

The second rule is the whole of the cumulativeness. prime-agent stores
`details.readFiles`/`modifiedFiles` on each compaction entry because its
entries are the only record of what was folded. nom's summary node already
names its folded nodes in `provenance`, and an append-only log keeps them
addressable forever, so the sets of an earlier fold are recovered by walking
that provenance. Nothing new is written to carry them; the position is the
durable thing, and its content is already there.

A file that was both read and modified counts as modified: the later,
stronger fact. Both lists are sorted and deduplicated, so the same set has
one rendering.

## 4. How it reaches the model

The fold candidate is the model's summary artifact. When the runtime decodes
a `nom_fold` call it appends the two lists to that text, in prime-agent's
form:

    <read-files>
    src/foo.ts
    </read-files>

    <modified-files>
    src/bar.ts
    </modified-files>

and publishes the appended text as the summary artifact, with the estimate
set to the new byte length. The appended block is bounded by the smaller of
two numbers: what is left of the source's recorded candidate limit, and what
is left of the source's own size. Paths are dropped from the end of each
list until the whole fits, and a fold too marginal to fit even the tags gets
no block -- a model that wrote a summary at the bound does not turn every
fold into a refused candidate, and a summary that only just compacted its
source is not pushed back over it. This is the one place the artifact is not
exactly the model's bytes, and it is deliberate: the block is nom's
statement about the fold, not the model's, and the model reads it back as
part of the summary on every later turn.

The bound is the *source's* recorded limits, not the route's current policy:
a configuration revision can reuse a route id with a different candidate
bound, and `activate-fold` enforces the source's.

The lists are not re-derived at render time. Rendering walks the node view,
not the store, and a summary node's provenance is not part of its rendered
segment; the artifact is what the model reads. Appending once, where the
artifact is made, keeps the render path unchanged.

## 5. What does not change

- **The fold source and its validation.** The set is read from the source;
  it does not affect selection, digest, or activation.
- **The summary node's shape.** No field is added. Its provenance is already
  the folded node ids, and that is what the recursion reads.
- **The reducer.** The computation is pure over a state the provider already
  holds, and happens in the provider decoder, which is where the artifact is
  published and where the candidate bound is known.
- **Budget, verification, cancellation.** As every position before: files
  change what the summary says, not who pays for the work.

## 6. Deferred, named so it is not silently dropped

- **Per-node justification.** Which node read which file is not carried; the
  set is the fold's, exactly as prime-agent's is the compaction's. The
  per-node grain is the same deferral `ASSUMPTION-AUTHORITY.md` §8 names.
- **Hosts and repositories.** The footprint also records `hosts` and
  `repositories`; only paths are carried. A network effect's destinations
  are a different question and are not asked here.
- **Paths as data.** A path is carried as text, exactly as the footprint
  records it; nom does not resolve it, and a path that no longer exists is
  still reported, because the summary is a record of what was done.
- **A fold of a fold with no raw source.** The recursion handles it (the
  inner summary's provenance is walked), but no test pins a three-deep
  chain; two deep is checked.

## 7. Break-tested checks owed

- A source with a `read-file` effect yields that path in the read set, and a
  `write-file` effect yields it in the modified set.
- A path both read and written appears once, as modified.
- A summary node in the source contributes the sets of the nodes in its
  provenance, so the sets accumulate across two folds.
- A fold candidate's published artifact ends with the two blocks, and a
  candidate written at the bound still activates with the lists truncated to
  fit rather than refused.
