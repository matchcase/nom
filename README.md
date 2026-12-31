# nom

**nom is a coding agent runtime that survives crashes.** Kill it mid-tool-call
and `nom recover` rebuilds the session from a SQLite event log. If an external
effect may already have started without a recorded outcome, `nom` pauses it as
`in-doubt` for explicit reconciliation instead of guessing or silently retrying.

- **Durable control state:** an event-sourced Chez Scheme backbone commits each
  accepted transition and its pending obligations atomically to SQLite, so a
  fresh process resumes cleanly after crashes.
- **Cache-native context & background folding:** shared prompt prefixes keep
  stable cache identities while asynchronous folding summarizes older
  protocol-closed history (and older summaries recursively) without discarding
  raw provenance.
- **Shared headless CLI & two-pane TUI:** a Rust/Ratatui terminal client and
  canonical S-expression CLI operate over the same durable session store.

[Theory](THEORY.md) · [Target architecture](ARCHITECTURE.md) ·
[Runtime contract](backbone/CONTRACT.md) ·
[Provider conformance](backbone/PROVIDER_CONFORMANCE.md)

## Quick start (no API key required)

Install the build prerequisites listed under [Build and test](#build-and-test),
build a self-contained bundle, and run an end-to-end scripted session locally:

```sh
make package-nom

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

Both `verify-store` and `nom-tui --check` report `store-valid` at the same
event sequence. Keep the three exports above set when reopening the scripted
session.

Input IDs are idempotency keys: retrying an identical input returns the
original result, while reusing an ID with a different principal or payload is
rejected. Under `NOM_PROVIDER_MODE=scripted` and `adversarial-openai`, all
five pricing variables default to `0`.

## Crash recovery and unresolved effects

When `nom drive` is killed while an opaque tool (such as `run-process`) is in
flight, the durable event log records that the effect started without a
committed observation:

```text
Run a tool call
  → Process dies mid-flight (e.g. SIGKILL)
  → nom recover reconstructs session state from SQLite
  → nom pending reports the unresolved `in-doubt` effect
  → nom resolve-effect records the explicit outcome
  → nom drive resumes from the reconciled state
```

The recovery sequence is explicit and idempotent:

```sh
dist/nom/nom recover ./nom.sqlite3 session:main
dist/nom/nom pending ./nom.sqlite3 session:main
# Inspect the workspace, then resolve the reported EFFECT_ID as succeeded or failed:
dist/nom/nom resolve-effect ./nom.sqlite3 session:main input:resolve \
  "$EFFECT_ID" failed "process was killed before completing"
dist/nom/nom drive ./nom.sqlite3 session:main
dist/nom/nom verify-store ./nom.sqlite3 session:main
```

[`scripts/test-durability.sh`](scripts/test-durability.sh) exercises this exact
`SIGKILL` sweep end to end. To run the automated verification suites:

```sh
make smoke          # Fast Scheme checks, lint, and indentation
make test-backbone  # Scheme test suites and source CLI
make test           # Full suite: Scheme, Rust/Clippy, packaging, and durability
```

## Architecture and runtime scope

One pure reducer owns session semantics; every asynchronous step resumes
through durable data:

```text
authenticated idempotent input
  → pure accepted transition
  → atomic events + durable continuation obligations
  → exact provider/tool preparation
  → durable start before external launch
  → typed terminal evidence
  → one-shot continuation
  → verification or an explicit unresolved/terminal state
```

Core subsystems shipped in the backbone:

- **Storage & replay:** SQLite event log, content-addressed artifacts,
  idempotent command bindings, rebuildable outbox obligations, replay
  verification (`verify-store`), and single-writer file leases.
- **Providers & cache accounting:** OpenAI-compatible HTTP transport and
  scripted/adversarial doubles, deterministic physical prompt-prefix identities,
  pessimistic cost reservations, cache-aware settlement, budget ceilings, and
  unsettled-exposure reconciliation. See
  [`backbone/PROVIDER_CONFORMANCE.md`](backbone/PROVIDER_CONFORMANCE.md) for
  the exact `openai-chat-v1` contract.
- **Context & recursive folding:** asynchronous onion folding summarizes a
  protocol-closed historical segment while active work continues on the exact
  tail; when summary layers grow large, the same fold operation compacts
  summary nodes recursively ("gigafolding") while keeping raw provenance.
- **Cells & branching:** temporary typed computations share one session
  identity, lineage, policy, and conserved budget tree, supporting
  deterministic `All` joins, cost-bounded splits with an explicit no-split
  route, immutable configuration generations, context/world forking (`fork`,
  `promote`), and retractable premises (`assume` / `retract`).
- **Typed tool authority:** validated proposals, policy rules, exact execution
  bindings, single-use approvals, durable start-before-launch, receipts,
  uncertain-effect reconciliation, and bounded adapters for `read-file`,
  `list-files`, `write-file`, `apply-patch`, `run-process`, and `git-status`.
- **Clients:** canonical S-expression CLI, trajectory/ledger projections, live
  cancellation, and the two-pane Ratatui TUI.

## Build and test

Development targets x86-64 Linux and macOS-style POSIX hosts:

- **Runtime & build:** Chez Scheme (`chez` and `petite` on `PATH`, with
  `petite.boot` beside the resolved `petite` binary), SQLite and libcurl shared
  libraries, Rust 1.88+, Git, Make, and standard POSIX tools.
- **Test & lint extras:** Clippy, Emacs (indentation checks), `rg` (ripgrep),
  GNU `timeout`, and Ruby (loopback HTTP test fixture).

`make test` exercises the CLI workflow from source and from the packaged
bundle, including process-death recovery, Unicode paths, live steering, and
rejection of stale package files. To run Rust lints alone:

```sh
cargo clippy --all-targets -- -D warnings
```

Build a relocatable bundle:

```sh
make package-nom
dist/nom/nom
dist/nom/nom-tui --help
```

The bundle embeds the Petite Chez runtime, compiled Scheme application, and
native Ratatui client, so end users do not need Chez or Rust installed (it
still depends on the target host's dynamic loader, SQLite, libcurl, libc, and
terminal library). `make release-smoke` records dynamic dependencies while
verifying Unicode paths and relocation. Release artifacts are target-specific;
Windows authority adapters are not implemented and fail closed rather than
claiming POSIX-equivalent containment.

## Two-pane terminal client

`nom-tui` inherits the same provider and pricing environment variables as `nom`
(keep the scripted exports from [Quick start](#quick-start-no-api-key-required)
to try it offline with `model:test`, or export the live provider variables
below with a real model name).

Initialize and open a new session in the TUI:

```sh
dist/nom/nom-tui --init \
  --workspace "$PWD" \
  --model model:test \
  ./tui.sqlite3 session:tui
```

Open an existing session:

```sh
dist/nom/nom-tui ./tui.sqlite3 session:tui
```

The left pane renders the durable conversation (messages, folded-history
markers, and reactions); the right pane renders the event-ordered development
view (cells, providers, tools, verification, context, cache/cost state, and
artifacts). Pending approvals and questions are selected in the bottom bar
without giving the UI authority over their semantics.

Key bindings: `i` prompt, `s` steer, `r` react, `g`/`n` grant/deny, `a` answer,
`d` drive, `x` cancel with reason, `Tab` switch panes, `?` full key map. In the
composer, `Enter` submits, `Ctrl-J` inserts a newline, and `Ctrl-T` cycles
coding, research, and verification work. A live driver may outlive the TUI;
reopening reconstructs state from SQLite.

The TUI runs a single `nom serve` process per session so steering and
cancellation cannot race a stale replay head. A nonblocking POSIX file lease
blocks concurrent writers on the same database while allowing read-only
projections from other terminals.

For automated checks, validate the versioned snapshot and store noninteractively:

```sh
dist/nom/nom-tui --check ./nom.sqlite3 session:main
```

## OpenAI-compatible provider

The default provider mode (`openai`) posts non-streaming OpenAI-compatible
chat-completion requests. If you ran the scripted quick start in the same
shell, switch back to `openai` and unset `NOM_SCRIPT`, then initialize a fresh
database and session with a real model name.

All five pricing variables are mandatory for live providers so an unconfigured
endpoint cannot silently look free: four integer microdollar rates per million
tokens plus `NOM_FIXED_MICROS_PER_REQUEST` (microdollars per request). Replace
the illustrative rates below with your endpoint's real prices (`0` is valid
only for a genuinely free endpoint):

```sh
export NOM_PROVIDER_MODE=openai
unset NOM_SCRIPT

export NOM_API_KEY='...'
export NOM_ENDPOINT='https://api.openai.com/v1/chat/completions'
export NOM_PROVIDER_ID='provider:openai'
export NOM_PROVIDER_IMPLEMENTATION='provider:openai-compatible:v1'
export NOM_PROVIDER_DEPLOYMENT='deployment:local'
export NOM_MODEL='gpt-4.1'

# Replace with your endpoint's actual integer prices in microdollars
# (per million tokens for the first four; per request for the fifth).
export NOM_INPUT_MICROS_PER_MILLION=2000000
export NOM_CACHE_READ_MICROS_PER_MILLION=500000
export NOM_CACHE_WRITE_MICROS_PER_MILLION=0
export NOM_OUTPUT_MICROS_PER_MILLION=8000000
export NOM_FIXED_MICROS_PER_REQUEST=0

dist/nom/nom init ./live.sqlite3 session:live "$PWD" "$NOM_MODEL"
dist/nom/nom send ./live.sqlite3 session:live input:one "Implement the request."
dist/nom/nom drive ./live.sqlite3 session:live
```

Reservations assume the highest input rate and zero cache hits. Reported usage
is verified against the stored route, and legitimate overruns exhaust the
relevant budget instead of rewriting history. Under `openai-chat-v1`,
`prompt_tokens_details.cached_tokens` accounts for cache reads and the
remainder is uncached input; compatible `prompt_cache_hit_tokens` and
`prompt_cache_miss_tokens` fields are accepted only when they agree with that
partition. Cache-write is protocol-defined as zero for this adapter.

### Optional runtime configuration

- `NOM_VERIFICATION`: `none`, or a canonical
  `(verification-contract (argv PROGRAM (ARG ...) CWD TIMEOUT_MS MAX_BYTES))`.
  `tests` is accepted syntactically and fails with
  `unsupported-verification-contract`: repository build files are untrusted
  code, so `nom` requires an explicit argv contract rather than auto-executing
  discovered test runners.
- `NOM_SESSION_BUDGET_MICROS`, `NOM_REQUEST_CEILING_MICROS`,
  `NOM_ATTEMPT_ALLOCATION_MICROS`: hierarchical microdollar ceilings.
- `NOM_CONTEXT_WINDOW` (plus fold thresholds and bounds): **measured in
  serialized bytes, not tokens.** Because byte-level BPE vocabularies emit at
  most one token per byte, serialized byte length bounds the tokens of the
  counted content without depending on a specific tokenizer. The `400000`-byte
  default corresponds to approximately 110,000 tokens on one measured DeepSeek
  request; token density varies with the tokenizer and workload, and provider
  JSON/chat-template framing adds overhead outside the byte count. Configure a
  smaller budget when a strict model-context limit is required. See
  `THEORY.md` §8.1 for details.
- `NOM_SPLIT_THRESHOLD`, `NOM_SPLIT_MAX_COST_NUMERATOR`,
  `NOM_SPLIT_MAX_COST_DENOMINATOR`: enable deterministic research/verification
  cell splits above a complexity threshold while bounding pessimistic cost
  relative to an unsplit request.
- `NOM_OUTPUT_LIMIT`, provider timeout/response bounds, endpoint scope, tenant,
  and region attribution.
- `NOM_PROVIDER_MAX_ATTEMPTS` (default `3`; `1` disables retries) and
  `NOM_PROVIDER_RETRY_BASE_MS` (default `250`): bound transport retries and
  jittered backoff inside a single provider attempt on transient wire errors
  and retryable HTTP statuses (`408`, `429`, and `5xx` except `501`/`505`)
  without changing configuration identity or invalidating prefix caches.
  Cancellations, oversized responses, and deterministic failures are never
  retried.
- `NOM_POLICY=autonomous` (at `init`): configures unattended execution where
  standard tool actions auto-approve. **This removes interactive approval from
  the path**: use only on workspaces and budgets you intend to risk. The choice
  is recorded durably at session creation. One safeguard remains: any footprint
  touching a dotted path (such as `.env` or `.ssh/id_ed25519`) still requires
  explicit approval.

## Command surface

Run `nom` without arguments for exact syntax. Command families:

- **Session and work:** `init`, `send`, `fork`, `promote`, `steer`, `drive`,
  `recover`, `cancel`, `serve`
- **Immutable configuration:** `revise-configuration`
- **Projections:** `status`, `chat`, `development`, `context`, `cost`,
  `pending`, `snapshot`, `events`, `trajectory`, `ledger`
- **Assumptions and evaluation:** `assume`, `retract`, `assess`, `assessments`
- **Suspended input:** `grant`, `deny`, `respond`
- **Durable memory & metadata:** `pin`, `unpin`, `react`, `unreact`
- **Fold recovery:** `retry-fold`
- **Uncertainty reconciliation:** `reconcile-effect`, `resolve-effect`,
  `reconcile-charge`, `release-exposure`
- **Store integrity:** `verify-store`, which re-derives session state from the
  event log to detect accidental corruption (it is not tamper evidence against
  an attacker who can rewrite the database consistently)

`fork DB SESSION INPUT_ID NODE TEXT` behaves like `send`, rooted at a stored
context node from `context` rather than at the frontier. The forked cell sees
history up to `NODE` in its own frame, allowing multiple futures from one past
without rewinding authorization state: a spent approval stays spent in every
branch.

Setting `NOM_FORK_WORLD=TREE_OID` forks the filesystem as well, running the
cell in a mount of a tree OID recorded in a prior receipt (`nom events`).

`steer` names a target frame so corrections land in the frame compiled by a
delegated or forked cell rather than the top-level session frame.

Every command emits a stable canonical S-expression. `snapshot` returns chat,
development, status, cost, and pending decisions from a single replayed state.

## Security boundary

Workspace file operations reject path traversal and symlink escape and use
descriptor-relative access on supported POSIX hosts. Atomic writes preserve
file modes and require exact absent-or-content-hash preconditions. Process
working directories are passed as live directory descriptors rather than
re-resolved paths, alongside bounded output, timeouts, process groups, and
cancellation.

These checks are not an OS sandbox. `apply-patch`, `run-process`, and Git are
classified as opaque effects where complete footprints cannot be proven, and
`run-process` network flags represent declared intent rather than enforced
isolation. Started opaque effects whose observation is lost enter `InDoubt`
and require explicit reconciliation; they are never silently retried.

The local CLI trusts the OS user and permissions on its database and workspace.
Code importing the low-level reducer, store, or adapter libraries directly is
part of the trusted computing base.

## License

Developed by Sarthak Shah ([matchcase](https://github.com/matchcase)) as an
independent research project under the [MIT License](LICENSE).

[`scheme/matchable.sls`](scheme/matchable.sls) retains Federico Beffa's ISC
notice for the Chez Scheme wrappers and Alex Shinn's public-domain dedication
for the matcher.
