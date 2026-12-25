# nom

**nom is a durable agent runtime and coding harness.** If the driver crashes
during a tool call, `nom recover` reconstructs the session from its event log.
When a process may already have run, the driver waits for reconciliation
before continuing.

- **Runtime.** An event-sourced Chez Scheme backbone uses continuation-passing
  style (CPS). SQLite commits each transition and its pending continuations
  together, so a new process can pick up where the last one stopped.
- **Context.** Cache-native prompt construction gives each shared prefix a
  deterministic identity. Asynchronous onion folding summarizes older turns
  while work continues on the exact tail. Recursive gigafolding summarizes
  those layers and preserves links to the raw history.
- **Interface.** A two-pane Rust/Ratatui TUI shows chat beside live tool
  calls, approvals, and costs. It reads the same session as the headless CLI.

[Theory](THEORY.md) · [Target architecture](ARCHITECTURE.md) ·
[Runtime contract](backbone/CONTRACT.md) · [Adversarial review](REVIEW.md)

**Try it without an API key.** After [setup](#build-and-test), run
`make package-nom` for the [scripted demo](#local-deterministic-run) or
`make test` for the full suite. The [crash test](scripts/test-durability.sh)
sends `SIGKILL` to a live driver and checks that repeated recovery leaves
uncertain effects marked `in-doubt`.

## What the harness implements

- a SQLite event store, content-addressed artifacts, idempotent inputs,
  rebuildable obligations, replay verification, and single-writer recovery;
- defunctionalized CPS records for work, provider calls, tools, user questions,
  approvals, verification, folds, joins, and cancellation;
- OpenAI-compatible HTTP and deterministic scripted providers;
- deterministic physical prompt-prefix identities and provider cache telemetry;
- asynchronous onion folding and recursive gigafolding with raw provenance;
- one shared session identity with typed, bounded cells, conserved allocations,
  deterministic `All` joins, cost-aware division, and an explicit no-split
  route;
- atomic immutable configuration generations: existing continuations retain
  their owned route while new work observes the replacement;
- pessimistic reservations, cache-aware settlement, budget ceilings, lost
  exposure, and authenticated reconciliation;
- typed proposals, policy, exact execution bindings, single-use approvals,
  durable start-before-launch, receipts, and uncertain-effect reconciliation;
- `read-file`, `list-files`, `write-file`, `apply-patch`, `run-process`, and
  `git-status` adapters with bounded inputs and outputs;
- live provider/process cancellation, verification, semantic projections,
  durable chat reactions, an event-ordered timeline covering every durable
  entity lifecycle, and a machine-readable CLI;
- a two-pane Ratatui client that keeps the relationship visible beside live
  development, with prompts, steering, reactions, approvals, questions,
  cancellation, recovery, and store verification.

The [provider contract](backbone/PROVIDER_CONFORMANCE.md) specifies how
adapters report usage, caching, failures, and cancellation.

## Architecture

One reducer owns session meaning. Everything asynchronous resumes through
durable data:

```text
authenticated idempotent input
  → pure accepted transition
  → atomic events + durable CPS obligations
  → exact provider/tool preparation
  → durable start before external launch
  → typed terminal evidence
  → one-shot continuation
  → verification or an explicit unresolved/terminal state
```

Cells are not separate assistants. They are temporary, typed computations that
inherit one initialization, lineage, policy, budget tree, and identity. Prompt
caching follows the same structure: stable shared prefixes are compiled once in
a canonical order, while request-local stimuli and tails remain suffixes.

Onion folding asynchronously replaces a protocol-closed historical segment with
a checked summary while current work continues on the exact tail. When summary
layers become large, the same fold operation consumes summaries as inputs.
There is no second “gigafold engine”; gigafolding is recursion at the data level.

## Build and test

Development targets x86-64 Linux and macOS-style POSIX hosts. Install Chez
Scheme (`chez` and `petite` on `PATH`), SQLite and libcurl shared libraries,
Git, Make, and standard POSIX tools. Packaging expects `petite.boot` beside
the resolved `petite` executable. The client requires Rust 1.88 or newer.
Tests also use Clippy, Emacs for indentation, ripgrep, GNU `timeout`, and
Ruby for a local HTTP fixture.

Run these from the repository root. The tests use scripted providers and a
loopback HTTP server.

```sh
make smoke          # Quick Scheme checks, lint, and indentation
make test-backbone  # Scheme suites and the source CLI
make test           # Full suite, including Rust, Clippy, and package checks
```

`make test` runs the CLI workflow from source and again from the bundle.
It also tests recovery after process death, Unicode paths, live steering,
and rejection of stale package files. To repeat the Rust lint check alone,
run `cargo clippy --all-targets -- -D warnings`.

Build a relocatable consumer bundle:

```sh
make package-nom
dist/nom/nom
dist/nom/nom-tui --help
```

The bundle carries the Petite runtime, compiled Scheme application, and native
Ratatui client, so its user needs neither Chez nor Rust installed. It still
relies on the target system's dynamic loader, SQLite, libcurl, libc, and
terminal library. `make release-smoke` records the host and native UI dynamic
dependencies while exercising Unicode paths and relocation. Release artifacts
must still be built and tested per target; Windows authority adapters are not
implemented and fail closed rather than claiming POSIX-equivalent containment.

## Two-pane terminal client

Initialize a session through the TUI:

```sh
dist/nom/nom-tui --init "$PWD" MODEL ./nom.sqlite3 session:main
```

Or open an existing session:

```sh
dist/nom/nom-tui ./nom.sqlite3 session:main
```

The left pane is the durable relationship: user and model messages remain
visible, folded history is marked, and reactions are attached to messages. The
right pane is the event-ordered development projection: cells, providers,
tools, verification, context, cache/cost state, and artifacts. The pending bar
selects approvals and questions without giving the UI authority over their
meaning.

Important keys are `i` to prompt, `s` to steer, `r` to react, `g`/`n` to
grant/deny, `a` to answer, `d` to drive, `x` to cancel with a reason, and
`Tab` to switch panes. `?` shows the complete key map. In the composer, Enter
submits, Ctrl-J inserts a newline, and Ctrl-T cycles coding, research, and
verification work. A running driver is intentionally allowed to outlive the
TUI; reopening the client reconstructs its state from the store.

The UI keeps one `nom serve` process for the session. That process owns the
runtime while provider/tool workers are live, so steering and cancellation
cannot race a completion from a stale replay head. A nonblocking POSIX file
lease rejects a second TUI or mutating one-shot CLI command for that database;
read-only projections remain available from another terminal.

For packaging and clean-machine automation, noninteractive mode validates the
versioned client snapshot and event store:

```sh
dist/nom/nom-tui --check ./nom.sqlite3 session:main
```

## Local deterministic run

All five price variables are integer microdollars per million tokens except the
fixed variable, which is microdollars per request. They are mandatory so an
unknown price cannot silently become free — for a provider that can charge.
A scripted provider answers from a canonical script inside the process, with no
endpoint and no account, so under `NOM_PROVIDER_MODE=scripted` and
`adversarial-openai` all five default to 0 and none of them appears below.

```sh
export NOM_VERIFICATION=none
export NOM_PROVIDER_MODE=scripted
export NOM_SCRIPT='((answer "The deterministic provider completed the request."))'

dist/nom/nom init ./nom.sqlite3 session:main "$PWD" model:test
dist/nom/nom send ./nom.sqlite3 session:main input:one \
  "Inspect this repository and report what you find."
dist/nom/nom drive ./nom.sqlite3 session:main
dist/nom/nom chat ./nom.sqlite3 session:main
dist/nom/nom verify-store ./nom.sqlite3 session:main
dist/nom/nom-tui --check ./nom.sqlite3 session:main
```

Both checks should report `store-valid` at the same event sequence. Keep the
three exports above in effect when reopening this scripted session.

Input IDs are idempotency keys. Retrying the exact same input returns the
original result; reusing an ID with a different principal or payload is
rejected.

## OpenAI-compatible provider

The default provider mode posts OpenAI-compatible chat-completion requests:

```sh
export NOM_API_KEY='...'
export NOM_ENDPOINT='https://api.openai.com/v1/chat/completions'
export NOM_PROVIDER_ID='provider:openai'
export NOM_PROVIDER_IMPLEMENTATION='provider:openai-compatible:v1'
export NOM_PROVIDER_DEPLOYMENT='deployment:local'

# Set these to the endpoint's real price snapshot.
export NOM_INPUT_MICROS_PER_MILLION=0
export NOM_CACHE_READ_MICROS_PER_MILLION=0
export NOM_CACHE_WRITE_MICROS_PER_MILLION=0
export NOM_OUTPUT_MICROS_PER_MILLION=0
export NOM_FIXED_MICROS_PER_REQUEST=0

dist/nom/nom init ./nom.sqlite3 session:main "$PWD" MODEL
dist/nom/nom send ./nom.sqlite3 session:main input:two "Implement the request."
dist/nom/nom drive ./nom.sqlite3 session:main
```

Zero prices are correct only for a genuinely free endpoint. Reservations use
the most expensive possible input class and assume no cache hit. Provider
usage is checked against the stored route and request, and overruns exhaust the
relevant budget instead of rewriting history. Under `openai-chat-v1`,
`prompt_tokens_details.cached_tokens` is cache-read input and the remainder is
ordinary uncached input. Compatible `prompt_cache_hit_tokens` /
`prompt_cache_miss_tokens` fields are accepted only when they agree with that
partition. Cache-write is protocol-defined as zero: a cache miss is not a
separately billed cache creation. The cache-write price remains part of the
generic route snapshot and conservative reservation, but is not applied by this
adapter.

Useful optional settings include:

- `NOM_VERIFICATION=none`, or a canonical
  `(verification-contract (argv PROGRAM (ARG ...) CWD TIMEOUT_MS MAX_BYTES))`.
  `tests` is accepted but always fails with `unsupported-verification-contract`:
  repository-discovered build files are untrusted code, and until a containment
  adapter can enforce filesystem and network authority, `nom` never
  auto-executes them. The exact argv contract is the explicit authority grant
  that replaces it, and "verified work" means precisely that this command
  exited zero;
- `NOM_SESSION_BUDGET_MICROS`, `NOM_REQUEST_CEILING_MICROS`, and
  `NOM_ATTEMPT_ALLOCATION_MICROS`;
- `NOM_CONTEXT_WINDOW`, fold thresholds and fold bounds. **The window is in
  bytes, not tokens.** `nom` measures capacity by the exact byte length of what
  it serializes, because a byte-level BPE base vocabulary makes one token per
  byte the floor and so byte length bounds token count from above for any
  tokenizer. It is a conservative measure by construction: a live DeepSeek
  request came back at 3.65 bytes per token, so a byte figure guards roughly a
  quarter of the tokens it names. The default of 400000 is sized for a 128k-token
  model at that ratio and is still a hard floor beneath it. Set it from your own
  model's window and your own measured ratio, and remember that the reserve for
  the static half, the model's turn, and one in-flight segment comes out of it;
  §8.1 of `THEORY.md` covers what the measure does and does not model;
- `NOM_SPLIT_THRESHOLD` to enable deterministic research/verification cells
  above a request-complexity threshold, plus
  `NOM_SPLIT_MAX_COST_NUMERATOR` and `NOM_SPLIT_MAX_COST_DENOMINATOR` to bound
  their pessimistic cost relative to one unsplit request;
- `NOM_OUTPUT_LIMIT`, provider timeout/response bounds, endpoint scope, tenant,
  and region attribution;
- `NOM_PROVIDER_MAX_ATTEMPTS` (total attempts, so `1` disables retrying) and
  `NOM_PROVIDER_RETRY_BASE_MS`, which bound the transport's exponential backoff
  over transient HTTP statuses. Neither is part of the configuration identity,
  so tuning them does not discard the prefix cache;
- `NOM_POLICY=autonomous` at `init`, for a session that runs unattended. Every
  tool then decides `auto`, so `nom drive` never parks waiting for a human to
  grant a file write or a process run. **This removes you from the
  authorization path**: give such a session a workspace you are willing to see
  modified, and a budget you are willing to see spent. The choice is made once,
  when the session is created, and is recorded durably with it. One exception
  survives — an operation whose footprint touches a dotted path (`.env`,
  `.ssh/id_ed25519`) still asks, because running unattended should not mean
  handing a third-party model the credentials that happen to sit in the
  workspace.

## Command surface

Run `nom` without arguments for exact syntax. The command families are:

- session and work: `init`, `send`, `fork`, `promote`, `steer`, `drive`, `recover`,
  `cancel`, `serve`;
- immutable configuration: `revise-configuration`;
- projections: `status`, `chat`, `development`, `context`, `cost`, `pending`,
  `snapshot`, `events`, `trajectory`, `ledger`;
- assumptions and evaluation: `assume`, `retract`, `assess`, `assessments`;
- suspended input: `grant`, `deny`, `respond`;
- durable memory: `pin`, `unpin`;
- relationship metadata: `react`, `unreact`;
- fold recovery: `retry-fold`;
- uncertainty: `reconcile-effect`, `resolve-effect`, `reconcile-charge`,
  `release-exposure`;
- integrity: `verify-store`, which re-derives the session from its events and
  detects accidental corruption. It is not tamper evidence: every anchor it
  checks against lives in the same database, so a consistently rewritten history
  verifies clean.

`fork DB SESSION INPUT_ID NODE TEXT` is `send` from a stored point in the
record rather than from its end. The node comes from `context`, which lists
each frame and walks one. Work opened there sees the record up to that node and
nothing after it, in a frame of its own -- so two forks at one node are two
futures from one past. It rewinds the context and not the state: a spent
authorization stays spent in both.

`NOM_FORK_WORLD=TREE_OID` forks the filesystem too: the cell runs in a mount of
that world instead of the session's workspace. The oid must be one this
session's log records producing — the `world` field of a receipt, which `nom
events` shows — because mounting materialises a whole tree where `write-file`
needs an approval per file.

`steer` names a frame for the same reason: a correction belongs in the frame
the cell being corrected compiles, and a delegated or forked cell does not
compile the session's.

Every command emits a stable canonical S-expression. `snapshot` returns chat,
development, status, cost, and pending decisions from one replayed state. The
Ratatui client renders one pane for the relationship and another for work
without becoming part of the runtime's authority or recovery model.

## Security boundary

Workspace file operations reject traversal and symlink escape and use
descriptor-relative access on supported POSIX hosts. Atomic writes preserve the
original mode and use exact absent-or-content-hash preconditions. Process
working directories are live directory authorities, not paths re-resolved after
validation; execution still has bounded output, timeouts, process groups, and
cancellation.

These checks are not an OS sandbox. `apply-patch`, `run-process`, and Git are
classified as opaque where their complete effects cannot be proven.
`run-process` network access is declared intent, not enforced isolation.
Started opaque effects whose observation is lost become `InDoubt` and require
reconciliation; they are never automatically retried.

The local CLI trusts the operating-system user and the permissions on its
database and workspace. Code that imports the low-level reducer, store, or
adapter libraries is part of the trusted computing base. The guardrails are
designed to contain untrusted model/repository data and crash or concurrency
mistakes; they are not a security boundary against malicious code already
running as the same user.

## License

Sarthak Shah ([matchcase](https://github.com/matchcase)) develops nom as an
independent research project under the [MIT License](LICENSE).

[scheme/matchable.sls](scheme/matchable.sls) retains Federico Beffa’s ISC
notice for the Chez Scheme wrappers and Alex Shinn’s public domain dedication
for the matcher.
