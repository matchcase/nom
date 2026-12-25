# Review issues

Findings from the strict review pass of 2026-07-28/29. Two independent agents
covered the authority/effect boundary and the Rust client plus the `nom serve`
line protocol. Backbone core soundness and the THEORY.md claim audit were run
separately.

Status values are `OPEN`, `DONE`, or `WONTFIX` with a recorded reason. An issue
becomes `DONE` only when the repair has executable evidence in the suite.

## Severity summary

| ID | Severity | Status | Summary |
| --- | --- | --- | --- |
| SEC-1 | Critical | DONE | `.git/` is an ordinary workspace path; auto-approved `git-status` runs `filter.*.clean` |
| SEC-2 | High | DONE | `setsid` child escapes the process group, defeating timeout and cancellation |
| SEC-3 | High | DONE | Approval projection carries no `args`/`execution-binding`; approvals are blind |
| SEC-4 | High | DONE | Auto-approved `read-file` reaches dotfiles and `.git/config` secrets |
| SEC-5 | Medium | DONE | `write-file` preserves the executable bit on overwrite |
| SEC-6 | Medium | DONE | `program?` restriction is cosmetic; `run-process` receipt footprint is false |
| SEC-7 | Medium | DONE | Context segments are unfenced, so file content can forge `(trust user)` |
| SEC-8 | Medium | DONE | Unbounded reported token usage can exhaust a session budget |
| SEC-9 | Low | DONE | TLS verification and proxy posture are implicit rather than asserted |
| SEC-10 | Low | DONE | `env -i` described as a credential boundary it cannot be |
| SEC-11 | Low | WONTFIX | Hardlinks read through workspace containment |
| SEC-12 | Low | DONE | `target-file-mode` re-resolves a path string after the fd-relative decision |
| SEC-13 | Low | DONE | `json-read-bytes` silently substitutes U+FFFD for invalid UTF-8 |
| SEC-14 | Low | WONTFIX | Dotfile escalation sees declared footprints only; auto `git-status` names dotfiles |
| TUI-1 | Critical | DONE | Pending selection is a bare index a refresh can move under the keypress |
| TUI-2 | High | PARTIAL | Frozen projection accepts decisions (fixed); oversized snapshot (fixed); `respond` unbounded |
| TUI-3 | High | FIXED | Every request blocks the render thread with no timeout; Ctrl-C is swallowed |
| TUI-4 | High | DONE | `lexpr` writer is not byte-identical to Chez `write`, so canonical form fails |
| TUI-5 | Medium | DONE | Composer text is destroyed when a request is refused |
| TUI-6 | High | DONE | One transport error is permanent; no reconnect, stderr discarded |
| TUI-7 | Medium | DONE | `nom init` mutates the database outside the exclusive lease |
| TUI-8 | Medium | PARTIAL | Abnormal termination leaves raw mode; recursive `Drop` can abort |
| TUI-9 | Medium | DONE | Client read bound is 64x the protocol bound; write side is unbounded |
| TUI-10 | Medium | DONE | Retries mint a fresh idempotency id, so a lost reply double-applies |
| TUI-11 | Low | DONE | Cached driver state is rendered as backbone truth |
| TUI-12 | Medium | DONE | `cancel` uses a client-derived root scope; `blockers` is positional |
| TUI-13 | Low | DONE | O(session) work per frame, and the snapshot is parsed twice |
| TUI-14 | Low | DONE | `budget_summary` and `blockers` are parsed but never rendered |
| TUI-15 | Low | DONE | `u16` truncation in composer cursor placement |
| TUI-16 | Low | DONE | Grapheme clusters are split by width and backspace |
| TEST-1 | High | DONE | No test sends a mutating request from the Rust client |
| BONE-1 | High | DONE | `read-canonical` runs Chez's reader before bounds; 13 stored bytes wedge replay |
| BONE-2 | High | DONE | A rejected bind leaks its statement and permanently retains the write fence |
| BONE-3 | High | DONE | Idempotency is keyed on the client-chosen input id; the content digest is decorative |
| BONE-4 | Medium | DONE | A duplicate-of-a-rejection counts as progress and spins the drive loop |
| BONE-5 | Medium | WONTFIX | The log has no hash chain, so coordinated truncation verifies clean |
| BONE-6 | Low | DONE | Assorted: blanket reducer guard, discarded WAL pragma, unlocked store readers |
| BONE-7 | High | DONE | `nom serve` reads a request line unbounded; 100 MB with no newline reaches 3 GB resident |
| BONE-8 | High | DONE | A non-UTF-8 filename collapses under U+FFFD, so untracked content changes without changing the git-state digest |
| BONE-9 | Medium | DONE | `list-files` reports the U+FFFD substitution as a path, naming a file that does not exist or the wrong one |
| BONE-10 | High | DONE | A JSON number is converted before its spelling is bounded; 500 KB of digits costs 16 s inside the lease holder |
| BONE-11 | Medium | DONE | The binary-artifact guards are unreachable, so binary content is inlined into billed prompts |
| BONE-12 | Low | DONE | Store contention surfaces as a raw SQLite error on the read path and an actionable one on the write path |
| BONE-13 | High | DONE | A tool-result node is estimated at its receipt envelope, not the file the renderer splices into it, so every fold bound reads a number an order of magnitude short |
| BONE-14 | High | DONE | Nothing bounds context growth inside one request, and the fold structurally cannot fire there, so a read-heavy request dies at compile with no answer |
| BONE-15 | High | DONE | A refused fold is a driver error, so an optimisation running beside the work halts the drive with ready obligations waiting |
| BONE-16 | High | DONE | An in-request fold loses the race against its own request: the tail grows past the rebase bound while the summary generates, so the fold is superseded and never lands |
| BONE-17 | High | DONE | A refused fold is re-submitted under an input id the store has already bound, so one rejection wedges folding for the rest of the session — silently, because BONE-15's skip swallows it |
| BONE-18 | High | DONE | `max-source-bytes` and `max-rebase-bytes` are in direct tension across a sparse set of closed nodes, so a history can have no legal split point at all and the fold is refused the instant it is requested |
| BONE-19 | High | DONE | The same tension exists between `max-source-nodes` and `max-rebase-nodes`, where it cannot be solved at all, so a history of many small nodes has no legal split however small its bytes |
| BONE-20 | Medium | DONE | `max-covered-pins` is the same tension in the pin dimension, where narrowing cannot relieve it: a global pin is covered by every source, so past the cap folding is off for the life of the session |
| BONE-21 | Medium | DONE | The source bound is required to hold one segment when it must reach one whole turn, so a route can admit every node it is offered and still stop short of the first node it could split at |
| THEORY-1 | High | DONE | "Inspectable authorization path" is defined without a human |
| THEORY-2 | High | DONE | `serialized_prefix_hash` does not cover a byte prefix of the request |
| THEORY-3 | High | DONE | Fold equivalence supports are structural; raw-history retrieval absent |
| THEORY-4 | Medium | DONE | THEORY.md denies a candidate state the implementation has |
| THEORY-5 | Medium | DONE | `RelevantProtocolView` is a scope filter; claimed exhaustiveness test absent |
| THEORY-6 | Medium | DONE | `pending-tools` is durable control flow outside the CPS algebra |
| THEORY-7 | Medium | DONE | REVIEW.md N3's "one exhaustive dispatcher" does not hold |
| THEORY-8 | Medium | DONE | The property and model-based test strategies do not exist |
| THEORY-9 | Medium | DONE | Division is presented as a cost tradeoff; reliability cost unmodeled |
| THEORY-10 | Medium | DONE | Token upper bound is over bytes sent, not provider templating |
| THEORY-11 | Medium | DONE | "Verified" is an operator exit code; `NOM_VERIFICATION=tests` always fails |
| THEORY-12 | Medium | DONE | Immutable generations have no policy revocation story |
| TUI-17 | High | DONE | Every submission outcome is reported to the operator as success |
| TUI-18 | Medium | DONE | `drive`/`recover` mutate outside the in-doubt protocol; `tick` never settles |

## SEC-1 — `.git/` is an ordinary workspace path (Critical)

`workspace-path?` (`scheme/nom/policy.sls:667`) rejects `..`, absolute paths,
`\`, `:`, and NUL, but treats `.git/config` and `.gitattributes` as ordinary
workspace paths. `run-git` (`scheme/nom/tools.sls:81`) neutralizes system and
global configuration and `core.fsmonitor`, but nothing suppresses the
repository-local `.git/config`, and `filter.<name>.clean` is not covered.
`git-state-digest` (`scheme/nom/tools.sls:228`) runs `git diff --binary`, which
applies clean filters.

`git-status` is `auto` in `default-rules` (`scheme/nom/policy.sls:92`), so the
execution step needs no approval at all:

1. approved `write-file .gitattributes` containing `file.txt filter=pwn`;
2. approved `write-file .git/config` adding `[filter "pwn"] clean = <payload>`;
3. proposed `git-status`, auto-approved, runs `git diff`, payload executes.

Demonstrated end to end against nom's own adapters with full user privileges.
`apply-patch` is a second trigger for the same digest path.

**DONE.** `.git` is refused as a path component, case-insensitively and at any
depth, in both `workspace-path?` (`scheme/nom/policy.sls:680`) and
`relative-components` (`scheme/nom/platform.sls:264`), so the proposal is
refused at validation before it can reach an approval prompt and the adapter
refuses it again if it somehow arrives. `run-git` also pins
`core.attributesFile=/dev/null`. Filters can only be defined in configuration,
and every configuration source is now either neutralized or unwritable, so a
`.gitattributes` write is inert. Evidence: `path-git-config`, `path-git-hook`,
`path-git-case`, `path-git-nested`, `path-gitattributes` in
`scheme/policy-tests.ss`; `git-directory-read-rejected`,
`git-directory-write-rejected` in `scheme/platform-tests.ss`.

## SEC-2 — process-group escape defeats timeout and cancellation (High)

Cancellation and timeout are `kill(-pid, ...)` on the spawned process group
(`scheme/nom/platform.sls:1590`). A child that calls `setsid(2)` leaves that
group; the reader threads then block on the inherited pipes at
`scheme/nom/platform.sls:1649`. Measured: `setsid sleep 20` under a 1000 ms
timeout ran 20006 ms and was recorded as `exited`, so the durable receipt
asserts a clean exit for a 20x bound violation. With a non-terminating child the
adapter never returns while holding the workspace lease and
`runtime-effect-lock`, deadlocking every later effect. Ordinary `nohup ... &`
backgrounding is correctly killed.

**DONE**, in two steps.

First, the false receipt: crossing the deadline now decides the outcome
regardless of what the direct child reported, so a run that overran its bound
can no longer be recorded as a clean exit. Evidence:
`group-escape-still-times-out` in `scheme/platform-tests.ss`, which reports
`timed-out` where it previously reported `exited`.

Second, the blocking. The reader threads are gone. Both pipe descriptors are
now non-blocking and are drained on the waiting thread, interleaved with
`waitpid`, so end-of-file is no longer something the adapter waits on: the
deadline bounds the drain, and a descendant still holding the pipes when it
passes is abandoned. Abandonment is safe precisely because there is no longer a
second thread that the cleanup path could close a descriptor underneath — the
hazard that made this half a separate change.

The escape can therefore no longer decide how long the workspace lease and
`runtime-effect-lock` are held. Evidence:
`long-group-escape-returns-at-the-bound` in `scheme/platform-tests.ss` runs
`setsid sleep 30` under a 300 ms bound and requires the call to return inside
5 s. Verified against the previous implementation: with the readers restored the
suite hangs and is killed at 25 s; with the drain it completes in 0.85 s.
`long-group-escape-duration-is-reported-honestly` additionally pins the reported
duration, since a receipt claiming 30 s would be accurate but useless.

stdin moved into the same loop rather than being written up front. That is not
incidental: a single-threaded reader that writes the whole payload before it
starts reading deadlocks against any child that fills a pipe buffer before
consuming its input. Evidence: `stdin-payload-reaches-the-child` and
`large-output-is-not-truncated-by-the-feeder`, which write a payload to a child
that first emits 200 KB — roughly three pipe buffers — and only then reads.

## SEC-3 — approvals are blind (High)

`client-pending` (`scheme/nom/client.sls:583`) emits
`(approval scope proposal execution-digest expires-at decided-by decision reason)`
and the proposal projection (`scheme/nom/client.sls:326`) omits `args` and
`execution-binding` entirely. The TUI label is therefore
`format!("{} · {}", ...)` over `entity[0]` and `entity[3]`
(`src/ui.rs:223`), rendering as `approval · waiting` with no path, argv,
content, or diff — in the TUI and in `nom pending` alike. The execution digest
underneath is exact; the human decision it gates is uninformed, which is what
makes SEC-1 practical.

**DONE.** `client-pending` is now version 2 and resolves each waiting
approval's proposal into an `(operation ...)` field carrying the tool, schema,
normalized arguments, effects, and containment
(`approval-summary`, `scheme/nom/client.sls`). Arguments were already bounded
because file content and patches are content-addressed refs, so this adds a
small fixed amount per waiting approval rather than reintroducing TUI-2's
growth. The client parses it into `PendingItem::detail` and the pending bar
grows to render it, capped at six lines. An operator now reads the tool, its
containment, and every argument before pressing `g`. Evidence:
`pending-operation-tool`, `pending-operation-path`,
`pending-operation-containment` in `scheme/runtime-tests.ss`; the operation
assertions in `parses_versioned_snapshot` in `src/model.rs`; the projection
version assertion in `scripts/test-cli.sh`.

## SEC-4 — auto-approved reads reach secrets (High)

`read-file` and `list-files` are `auto` (`scheme/nom/policy.sls:92`) and
`workspace-path?` has no dotfile policy, so `.env`, `.npmrc`,
`.aws/credentials`, and `.git/config` — which routinely carries
`url.https://user:TOKEN@host` rewrites — are readable with no approval,
published as artifacts, and folded into the next provider prompt.
`list-workspace-entries` hides `.git` (`scheme/nom/platform.sls:873`) but
`read-file` does not need the listing.

**DONE.** A proposal whose validated footprint touches a path with any
dot-prefixed component no longer takes the automatic decision:
`decision-for/footprint` (`scheme/nom/policy.sls`) escalates `auto` to
`approval`. The escalation is one-way -- an `approval` or `deny` rule is never
softened -- and reads from the footprint rather than from per-tool argument
names, so it covers tools that do not exist yet.

Dotfiles are not denied, because `.gitignore` and `.github/workflows` are
ordinary work. What is withdrawn is the *automatic* decision: the operator sees
the path and decides. A curated list of secret filenames was rejected as the
mechanism because it fails open on the next name nobody thought of, while this
fails closed.

Evidence in `scheme/policy-tests.ss`: `.env`, `.aws/credentials`,
`vendor/.npmrc`, `.ssh/id_ed25519`, and a listing of `.ssh` all decide
`approval`; `src/main.rs`, `src/main.test.rs`, and a listing of `.` stay `auto`;
and `approval-rule-is-not-weakened` pins the one-way direction. Confirmed to
fail against the unrepaired decision (`.env` decided `auto`).

Scope, stated plainly so the `DONE` is not read as more than it is: the
escalation sees the paths a tool *declares*. A tool whose footprint is the whole
workspace and whose containment is `opaque` declares no dotfile and so escalates
nothing. `git-status` is such a tool and is `auto`, so its output still names
dotfiles that a direct listing would escalate. That gap is SEC-14; it discloses
names, not content.

## SEC-5 — executable bit preserved on overwrite (Medium)

`target-file-mode` (`scheme/nom/tools.sls:441`) returns the existing mode, so an
approved write to `scripts/build.sh` or an existing `.git/hooks/pre-commit`
plants an executable payload. New files get `#o644`, which correctly blocks the
direct hook-creation route.

**DONE**, together with SEC-12; they are the same code. `target-file-mode` and
its two `stat(1)` invocations are gone, and with them the last path-string
resolution in the write path -- `write-file!` no longer calls
`resolve-workspace-target` at all. `atomic-write-workspace-file` now decides
the mode itself from `installed-mode-at`, which opens the existing file through
the same parent descriptor that authorized the write, with `O_NOFOLLOW`.

The rule is: executable stays executable, and nothing else is carried. The
prior mode is not copied, so the harness installs exactly `#o644` or `#o755`
and a write can never propagate a setuid, setgid, or sticky bit onto its
result. Preserving executability is deliberate -- dropping it would silently
break every script an agent edits, which is a functional regression, not a
security gain.

Evidence in `scheme/platform-tests.ss`: `executable-bit-preserved`,
`setuid-bit-not-copied` (a `#o4755` target becomes `#o755`),
`preserved-mode-is-canonical`, `non-executable-write-is-not-made-executable`
(a `#o600` target becomes `#o644`), and `new-file-is-not-executable`.

## SEC-6 — `program?` is cosmetic and the receipt footprint is false (Medium)

`program?` (`scheme/nom/policy.sls:736`) forbids `/` but admits `sh`, `bash`,
`env`, `python3`, and `perl`; `env` alone restores absolute paths and arbitrary
environment. Separately `validate-args` records
`(footprint (reads (cwd)) (writes (cwd)))` for `run-process` while marking
containment `opaque`; that footprint is durably written into the receipt and is
untrue. `process-path` (`scheme/nom/platform.sls:1131`) places
`$HOME/.cargo/bin` and `$HOME/.local/bin` ahead of the system directories, so
one approved `run-process` can shadow `git` for every later auto-approved
`git-status`.

**DONE**, treating the three parts as the three different things they are.

*The search path was the real escalation, and it is fixed.* Reproduced first:
a `git` dropped in `$HOME/.local/bin` printed `HIJACKED` for a `run-argv "git"`
through nom's own adapter. The per-user directories now come last, so a
shadowing copy loses to the real binary while a tool that only exists per-user
— the reason those entries are there — still resolves. Evidence:
`shadowing-git-is-not-executed` and `the-real-git-ran-instead` in
`scheme/platform-tests.ss`, confirmed to fail against the previous order. This
narrows rather than closes: on a host where `/usr/local/bin` or
`/opt/homebrew/bin` is operator-writable those are shadowing sites too, and
they cannot be dropped because on those hosts they hold the real binary. That
residue is recorded in the code, at the definition.

*The receipt was not false, but it was inconsistent.* The receipt field is
already named `declared-footprint` and `(containment opaque)` sits beside it,
so a reader has both facts. What was inconsistent is that `hosts` marked
unenforcement inline with `network-unenforced` while `reads` and `writes` did
not, so those two lists read like a guarantee for `opaque` tools and like a
guarantee for `path-checked` tools alike. They now carry `paths-unenforced`
where the adapter cannot enforce them. Evidence:
`enforced-read-footprint-is-a-guarantee`,
`opaque-read-footprint-says-it-is-unenforced`,
`opaque-write-footprint-says-it-is-unenforced`, and
`the-unenforced-marker-is-not-a-path` in `scheme/policy-tests.ss` — the last
because the marker shares a list with the paths the dotfile escalation reads.

*`program?` is cosmetic, and an allowlist would not fix it.* Restricting the
program name cannot restrict what `run-process` does, because the tool is
arbitrary execution by construction; a list admitting `make` and `cargo` but
not `sh` buys nothing, since `make` runs a shell. It is renamed
`program-name?` and documented as a shape check on an argument, naming the
`approval` rule as the boundary that actually holds. No behaviour change, and
none is claimed.

## SEC-7 — context segment framing is forgeable (Medium)

`segment-content` (`scheme/nom/provider.sls:557`) concatenates
`(canonical-string metadata)`, a newline, and the artifact text with no
delimiter or escaping. A file read through the auto-approved `read-file` whose
contents include a forged segment header is byte-indistinguishable from a
genuine one, so repository content can claim `(trust user)`. Nothing in the
authorization path consumes `trust`, so this grants no effect directly; it
degrades the model's ability to separate operator instruction from repository
content, which is the precondition for injection-driven SEC-1 and SEC-4.

**DONE.** The body now sits inside a fence derived from the SHA-256 of the
composed body, and the fence token is named in the metadata line.

Two rejected alternatives, recorded because both look adequate. A rarer
delimiter fixes nothing: adversarial content can contain any delimiter chosen
in advance. Escaping the body into a canonical string literal *is* a fix, and
was rejected on a different ground -- it turns every source file the model reads
into a single line of `\n` escapes, and the readability of that body is the
product.

The fence cannot be forged because closing it early requires content containing
its own digest, which is a preimage problem rather than a guessing one. It is
computed over the composition rather than over any single artifact, so
controlling one spliced-in linked artifact does not help either. Being a pure
function of the bytes, it is recomputed identically on replay.

The invariant is deliberately *not* "no forged header appears". The forged line
must survive -- it is what the operator typed, and a repair that dropped it
would satisfy a naive check while destroying the request. The invariant is that
every header-looking line outside a fence is a genuine one.

Evidence: `forged-header-is-enclosed-by-a-fence` and
`stimulus-survives-the-fence` in `scheme/provider-cache-tests.ss`.

A note on where that test had to be aimed, because the first two attempts were
aimed wrongly and passed against the unfixed code. nom's own canonical request
already encodes each message as a string literal, so no forged header can begin
a line in *those* bytes whatever the framing is. The attack lives one layer
down, in the decoded text the model reads. The test now decodes the request and
applies the invariant to the message strings, and in that form it fails against
the unfenced framing with two unfenced headers where there must be none.
## SEC-8 — unbounded reported usage (Medium)

`json-read` accepts arbitrarily large exact integers, `optional-usage-integer`
(`scheme/nom/provider.sls:1639`) applies no ceiling, and `route-usage-cost`
(`scheme/nom/policy.sls:537`) multiplies without a clamp, so a single response
reporting an enormous `prompt_tokens` permanently exhausts the session budget
through `reaccount-budget` (`scheme/nom/reducer.sls:181`).

**BLOCKED on a decision that is not mine to make.** Three treatments were tried
and each is rejected for a recorded reason; what remains is a policy choice
between two defensible answers.

*Not "settle above the reservation as unknown".* This bounds the damage to the
reserved amount, but it also disables a protection the suite states on purpose:
`known-overrun-exhausts-budget` in `scheme/reducer-tests.ss` asserts that a
provider reporting a real overrun exhausts the budget. That is correct when the
provider is honest — the money is actually gone, and continuing to spend past
the ceiling is worse than stopping. The reservation bounds the *bytes sent*
(`route-reservation` is called with `artifact-ref-length`), not tokens, so
provider-side templating can legitimately push the token count above it. An
above-reservation charge is therefore not evidence of a lie.

*Not "reject a report above the route's `output-limit`".* Tried, and it wedges
the machine: `architecture-tests.ss` failed with `fold did not terminate`,
because a refused `provider-terminal` leaves the attempt `started` with nothing
able to complete it. The same would happen in production to any provider that
counts tokens differently from the limit it was given. The bound is also weaker
than it looks — `output-limit` is a limit the provider is *asked* to honour,
not one this side can verify.

*Probably right, but needs a number.* Bound at ingestion instead:
`optional-usage-integer` already returns `'unknown` for anything that is not a
non-negative exact integer, and `'unknown` usage already has a designed,
non-wedging treatment (`unknown-provider-charge`, which holds the reserved
amount). Adding "or above a ceiling" to that predicate reuses all of it: no new
states, no wedge, and a genuine overrun still settles and still exhausts,
because a genuine overrun is a plausible number.

The open question was the ceiling. It must sit above any real report and below
anything that can blow a session ceiling, and the two constraints are further
apart than they look: `known-overrun-exhausts-budget` treats 10^13 input tokens
as a legitimate overrun that should exhaust, while real context windows are
around 10^7. A ceiling anywhere in that range decides whether that scenario is
"an expensive request" or "a broken report", and that is a judgement about how
much to trust a paid endpoint, not a fact about the code.

**DONE.** The operator chose 10^9 — two orders of magnitude above the largest
context windows in use, which leaves room for a provider that counts
differently or templates the request, and eleven below the point where the
arithmetic gets interesting. `usage-token-ceiling` in `scheme/nom/provider.sls`
now bounds `optional-usage-integer`, so an out-of-range count reads as
`unknown` and takes the path a missing count already took: the attempt
terminates, the reservation settles `unsettled` at the reserved amount, and the
anomaly is durable.

`known-overrun-exhausts-budget` did *not* need rewriting, and the reason is the
layering rather than luck. The ceiling sits at the trust boundary, where a
remote report enters; the reducer settles what it is told by a local adapter it
does trust. So the reducer's statement — a believed overrun exhausts the budget
— is unchanged and still tested, while the adapter no longer believes an
impossible number.

Evidence in `scheme/provider-conformance-tests.ss`: an `absurd-usage` response
reporting 10^12 prompt tokens joins the existing unknown-charge cases, and the
shared assertions were strengthened with `-budget-survives`, which pins the
property SEC-8 is actually about — an undeterminable charge must not be able to
end the session, since exhaustion is permanent. Confirmed to fail without the
ceiling (`absurd-usage-unsettled` settled the charge instead of holding it).

## SEC-9 — transport posture is implicit (Low)

`scheme/nom/http.sls:274` never sets `CURLOPT_SSL_VERIFYPEER`,
`CURLOPT_SSL_VERIFYHOST`, or `CURLOPT_FOLLOWLOCATION`. Today's behavior is
correct because it is libcurl's default, but it is not asserted, so a
differently built libcurl degrades it silently. `CURLOPT_PROXY` is not pinned,
so `https_proxy` from nom's environment routes provider traffic carrying
`Authorization: Bearer`.

**DONE.** All four options are set explicitly. `PROXY` is the one that mattered
in practice: an `https_proxy` in whatever environment nom was launched in
carried every provider request, including its `Authorization: Bearer` header,
through a host chosen by that environment.

Worth recording, because it is the failure mode this kind of fix invites:
`FOLLOWLOCATION` was first given the value 68, which is `MAXREDIRS`. The
constant compiles, the call succeeds, and nothing observable changes -- the
option simply was not being set. The correct number is 52. Both are now set,
under their real names, and the values were checked against `curl.h` rather
than recalled.

Evidence: `ambient-proxy-is-not-honored` in `scheme/provider-http-tests.ss`
points the ambient proxy variables at an address that refuses connections and
requires the request to succeed regardless. Confirmed to fail with the pin
removed. The fixture server accepted exactly five connections; the new request
needed a sixth, and a short count starved the cancellation test of a server
rather than failing it on its own terms, so the count now carries its reason.
## SEC-10 — `env -i` claim accuracy (Low)

`scheme/nom/platform.sls:1149` calls `env -i` the credential boundary. The child
runs as the same uid, so `/proc/<nom-pid>/environ` still yields `NOM_API_KEY`.
`CONTRACT.md` section 2 already scopes this correctly; the comment and the tests
at `scheme/platform-tests.ss:70` read stronger than the guarantee.

**DONE.** The comment now says what is true: the allowlist removes credentials
from the child's environment, which stops accidental leakage into subprocess
output, logs and crash dumps, and it is not a containment boundary, because the
child runs as the same uid and can read `/proc/<nom-pid>/environ`. It carries an
explicit instruction not to strengthen the claim again without an OS-level
sandbox behind it.
## SEC-11 — hardlinks read through containment (Low)

A hardlink inside the workspace to a file outside it is read verbatim by
`read-workspace-file`; `openat` with `O_NOFOLLOW` cannot detect it. Requires the
link to pre-exist or to be created by an approved `run-process`.

**WONTFIX, with the reasoning recorded so it can be revisited.**

The available detection is a link count above one on a regular file, and it is
the wrong shape for this. It does not identify the property that matters --
whether the other name lies outside the workspace -- because `openat` gives no
way to ask that; it only reports that *some* other name exists. So it flags
every legitimate hardlink and still misses nothing an attacker cannot arrange
differently. Comparing device and inode against a walk of the workspace would
answer the real question and costs a full tree stat per read, which is not
payable on the auto-approved read path.

The exposure it would buy is also narrow. The link must pre-exist in the
workspace or be created by an approved `run-process` -- and `run-process` is
`approval` in the default policy, so the operator has already authorised
arbitrary code that could simply read the file directly and print it. A
containment bypass that requires a strictly stronger authorisation than the
thing it bypasses is not worth a false-positive rate on every read.

What would change this: a workspace where hardlinks are known not to occur, so
the link-count test costs nothing; or `run-process` becoming automatic under
some policy, which would remove the "already authorised" argument entirely and
make this worth paying for.

## SEC-12 — `target-file-mode` re-resolves a path string (Low)

`write-file!` (`scheme/nom/tools.sls:459`) computes a `realpath`-based absolute
target and stats it for the mode, while the write itself is fd-relative with
`O_NOFOLLOW`. With an in-workspace symlinked parent the two can denote different
files, so the mode of a different file may be applied.

**DONE.** See SEC-5: the re-resolution is removed rather than hardened. The
mode is read fd-relatively through the authorizing parent descriptor, and the
`stat(1)` subprocess is gone from the write path entirely.

## SEC-13 — invalid UTF-8 silently repaired (Low)

`utf8->string` in `json-read-bytes` substitutes U+FFFD rather than rejecting.
The artifact digest is taken after re-encoding, so the binding stays honest; a
provider simply cannot express raw bytes and gets silent corruption.

**DONE.** `json-read-bytes` decodes through a transcoder with
`error-handling-mode raise`, so invalid input fails at the boundary instead of
being rewritten into legal JSON text. Evidence in `scheme/json-tests.ss`: bare
lead byte, overlong form, truncated sequence and surrogate encoding are all
rejected, with `valid-multibyte-utf8-still-decodes` as the control that the
rejection is not simply refusing everything. Confirmed to fail against
`utf8->string`.
## SEC-14 — dotfile escalation does not reach opaque footprints (Medium)

Found by the independent review pass over the SEC-4 repair, not by the original
review agents.

`decision-for/footprint` (`scheme/nom/policy.sls`) withdraws the automatic
decision when any path named in the validated footprint is hidden. That covers
tools which name the paths they touch. It does nothing for a tool whose
footprint is the whole workspace and whose containment is `opaque`.

`git-status` is exactly that tool, and it is `auto` in `default-rules`: its
footprint is `(reads ("."))`, and `.` is deliberately exempt from `hidden-path?`
because it denotes the workspace rather than a dotfile.

**Corrected, and downgraded from Medium to Low.** As first recorded this said
that `git diff --binary` puts tracked dotfile *content* into an auto-approved
receipt. That is wrong, and it was written from the reviewing agent's report
without checking the adapter. `git-state` (`scheme/nom/tools.sls:229`) is
consumed by exactly one caller, `git-state-digest`, which returns
`(domain-hash 'nom.git-state.v2 ...)`. The diff never leaves the process; the
receipt carries a hash. `git-status!` itself runs
`git status --short --branch --untracked-files=all`, whose output is paths.

What is actually true is narrower and still worth recording: **`git-status` is
`auto` and its output enumerates dotfile paths**, so `.env`, `.aws/credentials`,
and `.ssh/id_ed25519` are named in an automatic receipt even though SEC-4 now
requires approval to list `.ssh` directly. That is an inconsistency in what the
escalation is worth — name disclosure, not content disclosure, and names the
agent can obtain from any build file or lockfile besides.

The general point survives the correction: `decision-for/footprint` can only
reason about declared paths, and an `opaque` tool declares none. Whether that
should withdraw `auto` is a policy judgement with a real usability cost, and at
Low severity the cost is no longer obviously worth paying. Recorded rather than
fixed, deliberately.

**WONTFIX at Low.** Withdrawing `auto` from `git-status` is a one-line change
and would stop every status check for an approval, which is the most frequent
automatic operation in a coding session. What it buys is that dotfile *names*
stop appearing in an automatic receipt -- names the agent can already obtain
from any lockfile, build file, or `.gitignore`-shaped listing it reads
automatically. Paying continuous operator attention for that is a bad trade, and
the correction above is what makes it visible as a bad trade rather than a
Medium-severity hole.

Revisit if `git-status` ever returns content rather than paths, which is what
the original report mistakenly believed it already did.

## TUI-1 — selection index drifts under refresh (Critical)

`pending_selected` is a bare `usize` (`src/app.rs:126`) and `clamp_selections`
(`src/app.rs:523`) clamps without re-anchoring to the previously selected entity
id, while `tick` refreshes on a 750 ms timer. A frame showing approval `A`
followed by a refresh that replaces pending with `B` causes `grant_selected`
(`src/app.rs:386`) to grant `B`. The echoed `execution_digest` is read from the
same post-refresh item, so the reducer's `approval-binding-mismatch` check
passes: that check validates client-to-store agreement, never user-intent to
display agreement. The same defect covers deny, respond, and unreact. Only one
pending item is ever rendered (`src/ui.rs:234`), so nothing lets the user
cross-check.

**DONE.** Two independent mechanisms. `pending_anchor` records the identity of
the selected item, and `reanchor_pending` runs on every refresh so the index
follows its item across a reorder instead of pointing at whatever now occupies
the position. Separately `rendered_pending` records the item actually painted
in the last frame, and `grant_selected`, `begin_deny`, and `begin_answer` refuse
unless the item they are about to act on is that exact item. A refresh landing
between the frame the user read and the key they pressed therefore refuses with
`pending decision changed to <id>; look again` rather than acting; the next
frame paints the new item, so a deliberate second keypress is required. Evidence:
`a_decision_requires_the_item_that_was_rendered` and
`pending_selection_follows_its_item_across_a_reorder` in `src/app.rs`.

Not covered by the frame guard: `-` (unreact) still drops a reaction chosen
positionally. That is a relationship annotation rather than an authorization,
so it is tracked as its own low-severity item rather than gated here.

## TUI-2 — stale projection stays armed (High)

On refresh failure only `status` changes (`src/app.rs:176`); the snapshot is
retained and rendered identically to a live one, with decision keys armed.
`client-development` (`scheme/nom/client.sls:480`) projects the entire event log
with a 64 KiB per-entry bound against the 1 MiB whole-response
`canonical-byte-limit` (`scheme/nom/base.sls:82`), so snapshot size grows
monotonically and every later snapshot fails permanently once the cap is
crossed. `respond` additionally has no content binding
(`scheme/nom/client.sls:127`).

**PARTIAL.** The armed half is fixed. A failed refresh marks the projection
stale; `decision_is_visible` -- the single chokepoint every decision key already
passed through for TUI-1 -- now also requires freshness, and the footer paints
the state persistently rather than through a status line the next frame
overwrites. The projection is deliberately still shown: it is the best
information available, and blanking it would cost the operator the context they
need. What changes is that it stops being *authority*.

Evidence: `a_failed_refresh_marks_the_projection_stale` and
`a_stale_projection_disarms_the_decision_keys`, both confirmed to fail without
the gate.

The unbounded growth is fixed too. `chat`, `development`, `cost` and the
`client-status` protocol list all grew monotonically into one response bounded
by `canonical-byte-limit`, so a long enough session made every later snapshot
fail permanently and a working session became one no client could open. Each is
now a byte budget spent from the newest entry backward, and each reports
`(window KEPT DROPPED)` so the client can say it is showing a partial view
rather than silently claiming the session is shorter than it is. Bounding counts
would not have worked: a single entry may carry a 64 KiB preview, so any fixed
count still admits an illegal response. Scopes are listed separately and in
full, because the client needs the root scope to offer cancellation and scanning
a truncated list for it would make that depend on session length.

Evidence: `development-is-bounded`, `development-dropped-the-earliest`,
`development-kept-the-newest` and `snapshot-is-bounded` in
`scheme/scaling-tests.ss`, at 10,000 events; verified to fail without the bound,
where the projection does not merely exceed the limit but fails canonical
encoding outright.

Not fixed, and a separate defect that happens to share this entry: `respond` has
no content binding. It is not the "armed decisions" defect this issue is named
for.
## TUI-3 — blocking transport freezes the UI (High)

`read_service_line` (`src/harness.rs:111`) uses blocking `fill_buf` with no
deadline, called synchronously from the render loop. `serve-runtime`
(`scheme/nom-cli.ss:886`) dequeues only between drive batches, so a live
provider call stalls the reply and the UI stops redrawing and handling keys.
Raw mode has disabled `ISIG`, so Ctrl-C arrives as a `KeyEvent` that
`handle_normal_key` ignores. The existing live-steering test steers through a
shell fifo, which is not blocked, so it does not cover the Rust path.

**FIXED.**

Ctrl-C quits, from anywhere -- ahead of the help screen and the composer,
because an escape hatch conditional on which pane has focus is not one. This is
the more important half in practice: it is what a user reaches for when a
program stops responding, and it did nothing at all. Evidence:
`control_c_quits_from_anywhere`, confirmed to fail without the binding.

Reads have a deadline. Without one the render thread blocked on the backbone
indefinitely with no way to distinguish a slow answer from a dead service; on
expiry the child is killed and the exchange reports `Broken`, which the
reconnect path from TUI-6 already knows how to recover from. The bound is
deliberately generous, because exceeding it retires the service and a provider
call that legitimately takes a minute must not be mistaken for a hang.

The request path is asynchronous. The transport runs on its own thread behind
ticketed channels -- `begin` returns a `Ticket`, `poll` and `wait` collect
replies -- and the render loop keeps drawing throughout, with a spinner and an
elapsed counter naming what is in flight. `App` holds one in-flight `Pending`
and a queue of `Intent`s, so a keypress during a request is remembered rather
than dropped.

The fourth outcome this entry predicted -- a request in flight, alongside
applied, refused and broken -- is real, and is what the queue exists to handle.
An intent that mutates is preceded by a settlement when an input is in doubt,
because a second intent submitted while the first is unresolved is how one lost
reply becomes two durable inputs. A reply whose ticket nothing is waiting for is
dropped rather than allowed to reverse a verdict the operator has already read.

Two consequences of the restructuring were fixed with it. The deadline had been
unenforceable: it was checked between reads, and a service that goes silent
without closing its pipe parks the reader inside `fill_buf` where the check
never runs again. The worker now publishes the service pid and the waiting
client kills it, which is the only thing that ends that read; the pid is cleared
before the reap, never after, so it can never name a reused process. And the
service's own diagnostic went unquoted, because a dying service closes stdout
and explains itself on stderr at nearly the same moment on two different
threads -- both paths now wait, briefly and with a bound, for the service's
account of itself.

Residual, recorded rather than fixed: when a submission is refused and the
operator has already typed into a fresh composer, the refused text is not
restored -- the status says so rather than clobbering live typing.

## TUI-4 — canonical form divergence (High)

`read-canonical` (`scheme/nom/base.sls:176`) requires exact string equality with
`canonical-string`. `lexpr` writes zero-padded `\x00;` where Chez writes minimal
`\x0;`, writes `\x0B;`/`\x0C;` where Chez writes `\v`/`\f`, and leaves U+0085
and U+2028 raw where Chez escapes them. A `send` containing U+2028 — which
passes the composer filter and occurs in pasted text — is rejected as
`input is not in canonical form`. The Rust encoder never meets `read-canonical`
in any test.

**DONE.** The client writes requests with its own canonical writer
(`src/canonical.rs`) instead of `lexpr`'s. The escape table was derived by
running Chez's `write` over every scalar value rather than read off
documentation, which is how it captures the one asymmetry a reasonable person
would get wrong: Chez escapes U+2028 and leaves U+2029 alone, so a writer that
escaped both fails the byte-exact check exactly as surely as one that escaped
neither.

Evidence: `awkward_scalars_survive_the_canonical_boundary` in
`tests/service.rs` sends every scalar Chez treats specially -- U+0001 through
U+001F, U+007F, U+0085, U+2028, U+2029, quote and backslash -- through a real
backbone and requires the text back byte-identical. It goes through the real
service rather than round-tripping in Rust, because a Rust-only round trip
agrees with itself whatever it emits. Confirmed to fail against `lexpr`, with
the backbone answering `input is not in canonical form`.

## TUI-5 — composer text destroyed on refusal (Medium)

`src/app.rs:433` takes the composer before dispatch and `src/app.rs:482` never
restores it, so any refusal discards the typed prompt. The composer is a fixed
six rows with no scroll offset (`src/ui.rs:19`), so longer input is invisible
while typing.

**DONE.** A refused submission hands the typed text back to the composer. A
*broken* one deliberately does not: that submission may already be durable, and
returning the text would invite the operator to retype what is really a second
intent -- the defect TUI-10 repaired. The two outcomes were previously
indistinguishable at this point, which is why the fix depends on TUI-17 having
separated them first.

Evidence: `a_refused_prompt_is_returned_to_the_composer` in `tests/service.rs`,
which reacts to a message that does not exist -- a real backbone refusal -- and
requires the text back. Confirmed to fail without the restoration. Note that
`steer` with no active work was tried first as the refusal and turned out to be
*accepted*, which is worth knowing about that command.

The composer's fixed six rows with no scroll offset is not fixed and not
claimed: it is a separate rendering limitation from the data loss this issue is
named for.
## TUI-6 — one transport error is permanent (High)

`src/harness.rs:327` constructs the `Service` only when it is `None` and never
resets it on any failure path, so after the child dies every later request
returns EPIPE forever. `stderr` is `Stdio::null()` (`src/harness.rs:29`), so
backbone diagnostics are discarded. `Service` has no `Drop`, and
`std::process::Child::drop` neither waits nor kills.

**DONE.** `Harness::request` retires the service whenever an exchange comes
back `Broken`, killing and reaping the child so the next request opens a fresh
session. This is a precondition for BONE-3: a client that cannot reconnect
cannot ask what became of the input it is unsure about. `stderr` is now piped
and drained on a thread into a bounded buffer, and the tail is quoted in the
error, so a service death reports its own reason instead of `EPIPE`.

Evidence: `a_dead_service_is_replaced_on_the_next_request` in
`tests/service.rs`, which drives a wrapper that greets and then exits, asserts
the failure is `Broken` and carries the service's diagnostic, and then requires
the following request to succeed. Confirmed to fail against the unrepaired path
(the retirement disabled: the second request returns `Broken` against the same
dead child).

## TUI-7 — `init` writes outside the lease (Medium)

`mutating-cli-commands` (`scheme/nom-cli.ss:932`) omits `init`, and only that
list is wrapped in `with-exclusive-file-lease` (`scheme/nom-cli.ss:977`), while
`command-init` performs a durable `store-submit!`. `nom-tui --init` therefore
writes while another `nom serve` holds the lease.

**DONE**, though not by adding `init` to `mutating-cli-commands`, which is the
obvious repair and breaks every first run: the lease resolves its target with
`canonical-path`, and on a first run the database does not exist yet. That
attempt was made and `scripts/test-cli.sh` failed at the very first `init`.

The lease is now taken exactly when there is something to race with. If the
database is absent, no `serve` can hold a lease on it, and two simultaneous
first runs are already serialized by the store's own exclusive-locking fence.
If it is present, this is the re-initialization path the defect was reported
against.

Evidence in `scripts/test-cli.sh`: a background `flock` holds the database while
an `init` is attempted, which must be refused, and the following `init` must
succeed once the holder exits. The lease fails fast rather than waiting, so a
refusal is the observable, not a delay. Confirmed to fail with the clause
removed.

## TUI-8 — abnormal exit leaves the terminal broken (Medium)

Restoration lives only in `TerminalGuard::drop` (`src/main.rs:110`) with no
panic hook and no signal handling, so SIGTERM, SIGHUP, and SIGQUIT leave raw
mode and the alternate screen. On an ordinary panic the message is written into
the alternate screen and then erased, so the user sees nothing. Separately
`lexpr::Value`'s recursive `Drop` overflows the 8 MiB main stack at roughly
80,000 cons cells, aborting in both profiles; the client admits 64 MiB, so
safety currently rests on the backbone's node limit.

**PARTIAL.** Terminal restoration is reachable from all three paths that
matter. A panic hook restores *before* the default hook prints, so the message
lands on the real terminal instead of being written into the alternate screen
and erased with it -- previously a panic left the operator at a clean prompt
with no idea what had happened. Handlers for SIGTERM, SIGHUP, SIGQUIT and SIGINT
restore and `_exit`, because a signal does not unwind and `Drop` never runs. All
three routes go through one function guarded by an atomic, so a signal arriving
during unwinding cannot double-restore.

Not fixed: `lexpr::Value`'s recursive `Drop` overflowing the main stack at
roughly 80,000 cons cells. TUI-9 brought the client's read bound down from
64 MiB to the protocol's 1 MiB, which bounds how deep a reply can be far below
that, so the practical exposure is closed -- but the recursion is still
unbounded in principle and the mitigation is a bound elsewhere rather than a fix
here. Recorded as mitigated, not repaired.
## TUI-9 — bounds disagree across the boundary (Medium)

`SERVICE_LINE_MAXIMUM` is 64 MiB (`src/harness.rs:12`) against a 1 MiB
`canonical-byte-limit`. Nothing bounds what the client writes. `lexpr`'s reader
has a fixed recursion limit of 128 against `canonical-depth-limit` of 1024, so a
legal datum nested deeper than 128 is rejected by the client.

**DONE** for the two halves that matter. `SERVICE_LINE_MAXIMUM` is the
protocol's own 1 MiB rather than 64 MiB -- the disagreement was not a harmless
margin, since the client would accumulate up to 64 MiB for a line the backbone
could never legally have produced. The write side, previously unbounded, refuses
an oversized request before sending it, which keeps a certain rejection from
becoming an in-doubt submission.

Evidence: `an_oversized_request_is_refused_before_it_is_sent`. Without the write
bound the same request comes back `Broken` carrying `canonical input exceeds the
character bound` -- a rejection the client could not distinguish from a lost
reply.

`lexpr`'s fixed reader recursion limit of 128 against the backbone's depth limit
of 1024 is **not** fixed. It is a limit inside the dependency, not a constant
here, and reaching it needs a legal datum nested past 128 that the backbone
actually emits; no projection does today.
## TUI-10 — retries defeat idempotency (Medium)

`store-submit!` deduplicates on `input-id` (`scheme/nom/store.sls:773`), but
`App::next_id` (`src/app.rs:514`) mints a fresh id per attempt, so a retry after
a lost reply applies `send`, `steer`, and `react` twice. `grant` and `cancel`
are protected by reducer state checks. No id is persisted across restart.

**DONE.** The client-side half of BONE-3, recorded there. `next_id` still mints
the id, but the id now travels with the request inside `Submission` and
survives a failed attempt, so a retry is a retry rather than a second intent.
Persistence across restart remains absent and was not required for the defect
as reported: the exposure is a lost reply within a session.

## TUI-11 — cached driver state rendered as truth (Low)

`start_drive` (`src/harness.rs:311`) sets the local flag before the request and
`src/ui.rs:44` paints the driving indicator from that cache, corrected only by a
successful snapshot.

**DONE.** `Harness` tracks whether the `driving` flag came from a snapshot, and
the header paints confirmed and assumed states differently. The optimistic flag
itself is unchanged: leaving it set through a lost reply is the decision
recorded on `start_drive` under TUI-18, and this issue is about presenting that
assumption honestly rather than about revisiting it. Evidence:
`driving_is_unconfirmed_until_a_snapshot_lands` (`tests/service.rs`, real
backbone) and `driving_state_distinguishes_assumed_from_confirmed`
(`src/app.rs`).
## TUI-12 — client-derived scope and positional field (Medium)

`src/app.rs:297` sends a `root_scope` the client chose in `parse_status`
(`src/model.rs:293`) as the first parentless scope, where `send` and `steer`
have the backbone supply it. More than one parentless scope means `x` cancels
something other than what the help text promises. `src/model.rs:312` also
assigns `blockers` from `status.last()` positionally with no tag check.

**DONE.** `blockers` is found by its tag instead of being taken from
`status.last()`, which happened to be right and would have silently become
whatever was appended next.

For the scope, the client still cannot be handed one -- `cancel` has no
backbone-supplied scope the way `send` and `steer` do -- so it now refuses
rather than guesses. Every parentless scope is examined instead of stopping at
the first, and when there is more than one the cancel is declined with a stated
reason. Cancelling an arbitrary scope is worse than not cancelling, and the help
text presents the key as acting on the session root.

Evidence: `cancel_refuses_an_ambiguous_root_scope`, confirmed to fail without
the check.
## TUI-13 — per-frame cost (Low)

`src/ui.rs:91` and `src/ui.rs:177` rewrap every message and entry on every draw
regardless of viewport, and `src/harness.rs:205` re-serializes the parsed
snapshot to a string only to parse it a second time.

**DONE.** `visible_item_range` bounds wrapping to what the pane can paint, and
`parse_snapshot_value` reads the already-decoded reply instead of re-serializing
it to a string to parse a second time. Evidence:
`wrapping_a_session_is_bounded_by_the_viewport` (1000 messages, 12-row viewport,
three items wrapped) and `parses_an_already_decoded_snapshot_value`. Behaviour
preservation rests on the pre-existing
`two_pane_render_keeps_relationship_and_work_visible`.
## TUI-14 — parsed but unrendered fields (Low)

`Snapshot::budget_summary` and `Snapshot::blockers` (`src/model.rs:52`) are
populated and never referenced in `src/ui.rs`, so a client for a cost-metering
harness displays neither cost nor blockers.

**DONE.** Both are painted in the header. Evidence:
`cost_and_blockers_are_painted`.
## TUI-15 — `u16` truncation (Low)

`src/ui.rs:289` truncates an unbounded row count to `u16`, panicking in debug
and wrapping in release at roughly 65,500 wrapped composer rows.

**DONE**, and deliberately **without a regression test**. The cast is clamped.
Reproducing the panic needs roughly 65,536 layout constraints in a single split,
which exhausts allocation before it panics, and the panic is debug-only; a test
that cannot reach the defect is not evidence, so none is claimed here. This is
the one repair in the batch resting on inspection rather than a failing test.
## TUI-16 — grapheme clusters split (Low)

`src/ui.rs:305` and `src/ui.rs:403` force zero-width combining marks to width 1,
and `Composer::backspace` (`src/app.rs:93`) deletes one `char`, so combining
sequences render misaligned and edit incorrectly.

**DONE.** Editing and rendering both work in grapheme clusters with real
display widths. `insert` recomputes the cursor from the cluster boundary so that
typing a combining mark does not advance past the cluster it extends -- getting
that wrong leaves the cursor inside a cluster and the next backspace peels the
mark off its base. Evidence: `backspace_removes_a_whole_combining_sequence` and
`cursor_and_delete_move_by_grapheme` (`src/app.rs`),
`wrapping_keeps_combining_marks_attached_to_their_base` and
`cursor_position_counts_graphemes_not_chars` (`src/ui.rs`); the first two were
confirmed against the char-based code. `unicode-segmentation` was already
resolved at 1.13.3 through ratatui and is now a direct dependency at that same
version, so nothing new entered the tree.
## TUI-17 — every submission outcome is reported as success (High)

Found while building the TEST-1 harness; not in any of the four reviews.

`service-respond` (`scheme/nom-cli.ss`) answers `ok` whenever `service-dispatch`
returned without raising, and `store-submit!` returns rather than raises for
`rejected`, `duplicate`, and `idempotency-conflict`. The status is inside the
reply -- at index 1 of `(submission STATUS RESULT BATCH)` and at index 4 of
`(client-send MSG REQ WORK STATUS RESULT)` -- and the client read none of it.
`App::command` printed "command durably accepted" for a refused input, so an
operator whose `grant` was rejected was told it had been authorized.

Demonstrated directly: submitting `input:reused` twice with different text
returned a transport-level `ok` carrying
`idempotency-conflict (rejected idempotency-conflict "input:reused")`.

**DONE.** `Harness::submit` reads the submission status and returns
`Applied::Accepted`, `Applied::Duplicate`, or `RequestError::Refused`, and the
status line distinguishes an acceptance from an input that had already been
applied. Evidence: `reusing_an_input_id_for_different_content_is_refused` and
the `Applied::Duplicate` assertion in `resubmitting_an_input_id_applies_it_once`
(`tests/service.rs`); both failed against the pre-repair reading, which reported
the conflict as success.

## TUI-18 — `drive` and `recover` sit outside the in-doubt protocol (Medium)

Found by the independent review pass over the TUI-10/TUI-17 repair.

`App::submit` refuses to issue a new submission until an unresolved one is
settled, and `App::attempt` records the exact `Submission` on a `Broken`
exchange. Three request paths skip all of it.

1. `Harness::start_drive` sends `drive`, which mutates: it can run
   `runtime-recover!` and sets the driving flag (`scheme/nom-cli.ss:772`). On a
   `Broken` exchange it rolls the local `driving` flag back and reports a
   string, so the client believes it is idle while the backbone may be driving.
   The divergence itself is TUI-11; what is new here is that no settlement is
   even attempted. `drive` is at least self-idempotent — the recovery is
   `needs-recovery?`-conditioned and the flag is a set, not an increment — so a
   retry is safe. It is the reporting that is wrong, not the state.
2. `Harness::recover` is not idempotent in the same way. `runtime-recover!`
   loops submitting `(recover)` under a head-derived id until the result is
   `recovery-stable`; a retry after a lost reply submits one more `(recover)` at
   the new head. That is a redundant durable event rather than a duplicated
   operator intent, which is why this is Medium and not High.
3. `App::attempt` calls `start_drive()` on success when `auto_drive` is set, so
   settling an in-doubt input with `u` is immediately followed by an
   unaccounted mutating request.

Separately, `App::tick` calls `refresh()` rather than `update()`, so an
in-doubt input is never settled without an explicit keypress. The footer paints
the warning from persistent state, so nothing is silently lost, but the client
could resolve it on the next tick and does not.

**DONE.** `start_drive` and `recover` settle before issuing anything, and both
distinguish a refusal from a lost reply instead of reporting either as failure.
The optimistic driving flag now stands through a lost reply rather than being
rolled back, because `snapshot` overwrites it with the backbone's own answer on
the next successful refresh, and of the two ways to be wrong for that interval,
a slower poll costs less than a session that looks stalled. `recover` is
deliberately *not* retried on the operator's behalf: unlike `drive` it appends a
redundant `(recover)` on a retry, so the client reports the uncertainty and
leaves the choice.

`App::tick` calls `update()`, so an outstanding submission is settled by the
periodic refresh with no keypress. A failed settlement advances the refresh
clock too, or `tick` would retry an unreachable service on every frame.

Evidence in `tests/service.rs`: `a_lost_drive_reply_leaves_the_driver_assumed_running`
and `an_in_doubt_input_is_settled_without_a_keypress`, both confirmed to fail
against the previous rollback and the previous `tick`.

## TEST-1 — the Rust client sends no mutating request in any test (High)

`cargo test` is nine unit tests with no `tests/` directory. The `Service` layer,
every `Harness` method except `command_result`, all key handling, and the
canonical-form agreement every mutating request depends on are untested.
`scripts/test-tui.sh` exercises the protocol seriously but entirely from shell
through fifos; the Rust binary's only contact with a real backbone is `--check`.

**DONE.** `tests/service.rs` drives a real `nom serve` from the real `Harness`,
spawned through a generated wrapper that supplies the provider and cost
environment so parallel tests do not race on a shared one. Five tests, four of
which send mutating requests; the suite skips itself with a message when `chez`
is not on `PATH`.

## Properties confirmed sound

Recorded so that repairs do not regress them.

- The execution digest covers session, scope, proposal, tool, schema, normalized
  args, adapter implementation and deployment, effects, footprint, containment,
  preconditions, and policy version, with write content and patches as
  content-addressed refs. It is rechecked at grant request, at grant
  application, and again at effect start through a full recompute. No path was
  found to redeem a grant for different bytes, path, or argv.
- Authorization creation and `consumed` transition are one atomic transition
  with an `authorization-collision` refusal, so grants are non-replayable.
- Symlink containment holds: `openat`-relative traversal from an flock'd root
  descriptor with `O_NOFOLLOW | O_DIRECTORY` per component. `sha-condition?`
  admits only `(absent)` or `(sha256 ...)`, so a symlinked target can never
  satisfy a write precondition and the approve-then-symlink race is structurally
  impossible rather than time-checked.
- `shell-quote` is the correct single-quote construction with NUL rejection, and
  argv validation bounds count and size, so no argument-injection path into
  `/bin/sh -c` was found.
- One shared `validate-args` serves both the provider wire decoder and the
  reducer transition, so the two boundaries cannot disagree on well-formedness.
- The JSON parser enforces depth 256 and 10,000 nodes, rejects duplicate keys and
  lone surrogates, and validates RFC 8259 number spelling separately from
  `string->number`.
- The API key lives only in an adapter closure; what persists is a double hash
  used as scope identity. It reaches no log, artifact, projection, or receipt.
- Client framing is unambiguous: `lexpr` escapes every newline, so user text
  cannot split or inject a second request. Request correlation checks id, arity,
  and status, and the service emits exactly one response per input line.
- The `flock` lease is released by the kernel on abnormal exit, so process death
  does not strand it. TUI-7 is a scope gap, not a leak.
- No `unsafe` in `src/`, and `cargo clippy --all-targets -- -D warnings` is clean.

## Theory findings

From the claim-versus-implementation audit of `THEORY.md`, `CONTRACT.md`,
`PROVIDER_CONFORMANCE.md`, `README.md`, and `REVIEW.md`. The auditor's overall
verdict: the theory holds for the half of the system it models — durable state,
one-shot continuations, crash taxonomy, cryptographic authority binding — and
does not hold for the half it never models, the human in the authorization loop
and the semantic content of a fold. The characteristic failure is precision
inflation: a mechanism that exists in a simpler form described in the vocabulary
of the form it does not have.

Every finding below is now resolved, and all twelve were resolved the same way:
by correcting the document rather than by building the mechanism its wording
implied. That is the right disposition for precision inflation — the code was
not wrong, the description was — but it means the resolutions are prose and the
gaps they now name are real. Four are worth carrying forward as work rather
than as documentation: a retrieval path from a work unit back to raw evidence
(THEORY-3, which also unblocks 18.11's quality gate), a partition test over
`protocol-kinds` (THEORY-5), `pending-tools` as a record with a closure
condition (THEORY-6), and a policy revision that re-decides unconsumed
authorizations (THEORY-12).

### THEORY-1 — the authorization path is defined without a human (High)

`CONTRACT.md:21` claims no built-in effect executes "without an inspectable
authorization path", and THEORY.md section 11 spends its length on the binding
and none on who inspects it. The sharper form of SEC-3: the one thing a human
could see was `raw-artifact`, the model's own untrusted JSON tool call, in a
different pane correlated by proposal id, while the runtime's authoritative
typed interpretation was never projected. The human was asked to approve a
digest and offered the untrusted preimage as the only readable evidence — the
exact inversion the architecture exists to prevent, reproduced one layer up.
SEC-3's repair closes the mechanism; the theory still has no principle from
which SEC-1's `.git` guard follows, because section 11.2's `Footprint` is a list
of paths with no notion of paths that are themselves executable authority.

**DONE.** Documentation repair, in three places. Section 11.2 now states the
principle the `.git` guard is an instance of — a write is an execution proposal
whenever the bytes written are read as a program by any effect the runtime can
later take, and such a write must be judged against the authority of the effect
it arms — and then says plainly that `nom` enumerates this class rather than
inferring it, names build files and `.envrc` as the same class caught only by
the dotfile escalation, and records that the classifier which would close it
does not exist. New section 11.9 specifies the human link: the operator decides
on the runtime's validated interpretation, never the model's account of it,
with the four properties that projection must have and an explicit statement
that `nom` models no approval fatigue, no per-turn approval limit, and no
"approve this pattern" — the mechanism guarantees the person saw the
authoritative value, not that they read it. Section 11.10's non-guarantee list
gains both. `CONTRACT.md:21` now defines "inspectable authorization path" to
include its reader, since an approval rendered from the raw proposal satisfies
the letter of the phrase and inverts its purpose.

### THEORY-2 — the prefix hash does not cover a prefix (High)

`THEORY.md:1384` claims `serialized_prefix_hash` "covers the exact provider
request prefix"; `README.md:14` repeats it. `serialize-request`
(`scheme/nom/provider.sls:800`) hashes a separately constructed object, and the
request actually sent (`scheme/nom/provider.sls:770`) places `tools` after the
volatile stimulus, so the hashed value is not a byte prefix of the request at
all. Consequently section 9.1's `P(w) = G || M || A || T || S || L` layering
does not describe this system: sharing a work kind extends physical reuse by
zero bytes, and the only real shared prefix is `G || M`. Correctness does not
depend on this and invariant 17.5 is honest that internal provider cache
behavior is unprovable; the word "exact" is what fails.

### THEORY-3 — fold equivalence is asserted structurally (High)

Section 10.3 is candid that an LLM summary cannot prove equivalence and rests
the claim on provenance, pinned constraints, validation, and raw-history
retrieval. Provenance and pins are real. Validation is entirely structural —
digest, path exactness, protocol closure, covered pins, rebase bounds — and
nothing inspects the summary's content. Raw-history retrieval, named at
`THEORY.md:1780`, does not exist: there is no such tool and no artifact-by-digest
read in the CLI, so nothing downstream of a fold can check a summary against its
sources. Section 18.11's fold-quality golden tests do not exist. For recursive
gigafolding there is an operational argument and no error argument: if a fold
can distort a fact, folding summaries composes distortions with no bound, and
the reductive check forces compression at each level. Sub-finding: "no
gigafold-specific scheduler is required" is true of the transition only; the
selector has an explicit `gigafold?` branch with its own anchor rule
(`scheme/nom/context.sls:1027`).

**DONE.** Documentation repair, in four places. Section 10.3 now separates the
four supports and says what each covers: provenance and pins are load-bearing
and put anything a pin protects outside the reach of summary error; validation
is structural and would pass a candidate that faithfully describes a different
conversation; raw-history retrieval does not exist — the evidence is durable
but no tool reaches it, no `default-rules` tool reads an artifact by digest,
and an operator's `nom events`/`nom context` stop at the reference — so the
honest claim is that a fold's coverage is verifiable and its content is not.
The recursive case gets the error argument it lacked: nothing bounds semantic
drift across levels and nothing measures it. Section 10.10 marks which of its
five mitigations are implemented and notes that only mechanical field
validation can fail a candidate. Section 18.11 is labelled unimplemented and
records that it is blocked on a mechanism — compiling a raw-history baseline
for an already-folded lineage — rather than merely unwritten. Section 10.4
states the `gigafold?` selection rule instead of implying selection is uniform.

### THEORY-4 — THEORY.md denies a state the implementation has (Medium)

`THEORY.md:1720` states "there is no replayable unjudged candidate state".
`fold-request` has states `(requested generating candidate activated rejected
failed superseded)` (`scheme/nom/domain.sls:196`) and the reducer commits a
durable `fold-candidate-ready` event carrying a `candidate` field
(`scheme/nom/reducer.sls:2104`). `CONTRACT.md:181` lists `Candidate` and is
correct; THEORY.md is stale. No correctness impact, but it is a load-bearing
"we deliberately do not have this" claim in the document reviewers read first.

**DONE.** Documentation repair. `THEORY.md` now states what is actually true and
is the property worth claiming: the fold holds no state outside the request's
own lifecycle, `FoldCandidateReady` commits before the validation obligation so
an interrupted fold resumes judgement rather than regenerating the summary, and
the unjudged candidate carries no meaning the reducer has not yet checked.

### THEORY-5 — RelevantProtocolView and its missing test (Medium)

`THEORY.md:1190` describes "deterministic transitive closure over ownership,
causality, await targets, and conflict-relevant footprints under a versioned
selection policy". `relevant-protocol-view` (`scheme/nom/context.sls:588`)
filters active protocol entities by string equality of scope. Safe, because a
coarser selection cannot omit what a finer one keeps, but the mechanism
advertised as the reason folding is safe under open protocols is a scope
filter. `THEORY.md:1186` also claims an exhaustiveness test enforces projection
coverage; no such test exists, and `protocol-entity?` fails open, so an entity
kind missing from `protocol-kinds` vanishes from the projection silently.

**DONE.** Documentation repair. Section 8.1 now describes the selection rule
that exists — active protocol entities whose resolved scope matches by string
equality, with `entity-scope` resolving a verification through its request and
a workflow continuation through its attempt — and states why the difference is
safe in the direction that matters: scope equality is coarser than the closure,
so it can only over-include, and what it costs is prompt size rather than
correctness. The closure is named as the thing to build when concurrent scopes
make the difference measurable, with the versioned selection policy as the
reason that is a version bump. The exhaustiveness claim is withdrawn and
replaced with what the two lists actually are (15 protocol kinds out of 25 in
the schema table, the other ten named) and how each omission fails: absent from
`protocol-kinds` is silent and dangerous, absent from `terminal-protocol-state?`
accumulates visibly. The partition test that would close the dangerous
direction is specified.

### THEORY-6 — `pending-tools` is control flow in a field (Medium)

`work-attempt` carries a durable mutable `pending-tools` field
(`scheme/nom/domain.sls:150`) holding not-yet-opened tool calls; only the first
becomes a proposal and await, the rest are drained later
(`scheme/nom/reducer.sls:3312`). This is the shape sections 1.3 and 7.2 forbid —
"what happens next" as an entity field rather than a typed record with a stable
id — and it contradicts `CONTRACT.md:176` and invariant 17.4, which claims the
active protocol projection includes every not-yet-closed proposal. The design is
defensible; its cross-cutting invariant is enforced by seven scattered
assignments with no structural guarantee for the eighth.

**DONE.** Documentation repair. Section 7.2 now names the queue as a deliberate
exception to section 1.3, gives the reason it exists — providers return several
tool calls per turn and only one await may be open — and states the cost
precisely: it is absent from the active-protocol projection, absent from
`CONTRACT.md`'s record list, and its invariant is maintained by nine assignment
sites, seven clearing it on a terminal path, where a tenth terminal path that
forgot to clear it would be neither a type error nor a replay failure but a
queue that never drains. It also records what the atomic collision check does
buy, and names the repair: make it a record so it gets a closure condition and
`validate-projection` can reject a terminated attempt that still owns queued
calls. Invariant 17.4 and `CONTRACT.md` section 5 now state the exception
rather than contradicting it.

### THEORY-7 — N3's dispatcher defense does not hold (Medium)

`reduce` (`scheme/nom/reducer.sls:6101`) is a 40-line router with an `else`
clause and `deliver` is a second one, also with an `else`; Chez performs no
exhaustiveness checking, so neither is exhaustive in any enforced sense.
Semantic ownership lives in 154 top-level definitions whose largest are
`cancel-work` at 315 lines, `apply-grant` at 240, and `finish-work` at 216.
THEORY-6 is the concrete refutation: a cross-cutting durable-state invariant had
to be replicated by hand at seven sites. N3's criterion — a module boundary must
narrow authority — is fair; the conclusion that one file is therefore the review
point is a different and unsupported claim.

**DONE.** Documentation repair. `REVIEW.md` keeps N3's disposition and its
criterion, both of which stand, and corrects the sentence that does not: it
records that both routers carry an `else`, that Chez enforces no
exhaustiveness, and that semantic ownership is spread over 154 top-level
definitions in 6,176 lines with `cancel-work` at 315, `apply-grant` at 240,
`finish-work` at 216, and `start-children` and `provider-prepared` at 215. It
cites THEORY-6 as the refutation — the queue invariant needed nine hand-written
sites because no dispatcher owns it — and then states what actually carries the
authority argument and is enforced: only the reducer mutates, handlers return
events and obligations, no handler drives work or calls an adapter, the driver
only redelivers. Those hold by CPS contract and `validate-projection` rather
than by file layout, which is the real reason the split was declined. The
review point for semantic ownership is named as section 17's invariant list.

### THEORY-8 — the falsifying test strategies do not exist (Medium)

Section 18.2 names 35 property tests and section 18.3 specifies a model-based
reference machine driving randomized commands and crashes. Neither exists: every
test is a hand-written check against a fixed scenario, with no generator,
shrinker, or reference model. This matters more here than elsewhere because the
properties are the theory: `workflow_continuation_applies_at_most_once` is
asserted for one scripted race rather than over generated interleavings.
REVIEW.md's evidence section lists check counts and never mentions that 18.2 and
18.3 are unimplemented.

**DONE.** Documentation repair. Both sections are labelled unimplemented.
Section 18.2 states why the gap is not cosmetic — a scripted test can only fail
on the case its author imagined, so the list is a specification of intent and
the suite is a set of regression anchors under it — while crediting the
scripted coverage that is genuinely strong (real fault injection at committed
boundaries, structural assertions over the whole reducer, raw bodies through
the production interpreter) and naming what is missing as search. Section 18.3
records the design constraint that makes it the harder of the two: a reference
machine that duplicates the reducer tests only transcription, so the tractable
version models a projection — entity counts by kind and state, the
one-waiting-await rule, obligation readiness, the reserved/settled/unsettled
budget partition — and that is specified as the shape to build. `REVIEW.md`'s
evidence section now carries current counts (they had drifted: 19 policy → 37,
20 platform → 36, 33 runtime → 46, 9 Rust → 34, and others) and says plainly
that a check count measures how many cases someone thought to write down and
not whether 18.2's properties hold. 18.2/18.3 join the list of things outside
local conformance.

### THEORY-9 — division's reliability cost is unmodeled (Medium)

`evaluate-join` (`scheme/nom/reducer.sls:4319`) releases only when every child
is terminal and fails the parent outright on any child failure, so division is
all-or-nothing: n children are n independent chances to lose the whole request
and its spent allocation. Section 13's test is a pure cost-ratio comparison with
no term for success probability, so division is presented as a cost tradeoff
when it is a cost-versus-reliability tradeoff whose reliability side is
monotonically worse and unmeasured.

**DONE.** Documentation repair. Section 13 now states the all-or-nothing join
and its consequence — roughly `p^n` for an `n`-way split, `n` independent
chances to lose the parent and everything spent on its siblings — and says the
admission test has no term for it. It does not invent a model: `p` is not
knowable in advance, which is the same reason routing is static. What it adds
is that the measurements already recorded (verification outcome, terminal
reason, reserved-versus-settled exposure) suffice to estimate joint success
rate per child count after the fact, that the maximum-ratio check bounds the
cost of a split rather than justifying one, and that the all-or-nothing join is
a choice — a partial-success join trades the reliability cliff for a harder
synthesis contract — rather than a consequence of the design.

### THEORY-10 — the token bound is over bytes sent (Medium)

`THEORY.md:1226` calls exact UTF-8 byte length "a conservative
tokenizer-independent token upper bound". It bounds tokens over the bytes `nom`
serializes and says nothing about the provider's chat-template rendering, which
adds control tokens `nom` never sends. The arithmetic in `route-reservation`
(`scheme/nom/policy.sls:493`) is genuinely careful, including an explicit
rounding-slack correction; the claim should be restated as an upper bound on
bytes sent, leaning on the fact that overruns are detected rather than assumed
away.

**DONE.** Documentation repair. Section 8.1 now states why byte length bounds
tokens at all — a byte-level BPE base vocabulary makes one byte the floor, so
no tokenizer emits more than one token per input byte — and then names *two*
layers between the measure and the billed request, not one. The finding names
the provider's chat template; checking the code found the earlier gap as well.
The sum is over `canonical-bytes` of the local tail, pins, protocol view, and
tool bundle plus node and artifact lengths — that is, over the canonical Scheme
encoding — while the adapter sends JSON, so the object structure, key names,
and string escaping are already outside the count before the provider's
template adds its role delimiters and re-rendered tools. The section now calls
it a capacity measure over compiled content rather than an upper bound on
billed tokens, and records that `nom` does not model the JSON envelope and
cannot model the template. What covers the residual is named as detection
rather than arithmetic: pessimistic reservation with the rounding slack,
`provider-reported-overrun` as an ordinary provider-terminal failure with
budget reaccounting and a recorded next action, and settlement against reported
usage.

### THEORY-11 — "verified" is an operator exit code (Medium)

`verification-command` (`scheme/nom/runtime.sls:162`) returns `#f` for
`(verification-contract tests)`, deliberately and with a sound comment about
untrusted build files, so every such verification fails with
`unsupported-verification-contract`. The only working contract is an exact argv
the principal supplies. The design is defensible; `README.md:207` listing
`NOM_VERIFICATION=tests` among useful optional settings with no indication that
it always fails is not.

**DONE.** Documentation repair. `README.md` now lists `none` and the argv
contract as the settings that work, records that `tests` always fails with
`unsupported-verification-contract` and why, and states plainly that "verified
work" means the operator-supplied command exited zero.

### THEORY-12 — no revocation story (Medium)

Generation pinning is implemented and tested, and section 5 states its
consequence plainly. The unaddressed pressure: a user who sees the model
behaving badly and tightens policy has done nothing to work already in flight,
including a proposal already awaiting approval under the old policy. The only
remedy is cancellation. For a system whose safety story is that policy
authorizes every effect, the absence of any emergency-revocation discussion is
an omission rather than a detail.

**DONE.** Documentation repair. Section 5 now states the consequence directly —
tightening policy revokes nothing in flight; an awaiting proposal keeps the old
decision, a granted authorization stays spendable, a prepared effect keeps its
old binding — and then inventories what does exist, which is all under
cancellation rather than policy: scope cancellation revokes waiting approvals
and unconsumed authorizations and aborts prepared effects before start, and
approvals expire on their own five-minute default deadline. It names the one
case with no story at all, a started effect, whose only outcomes remain
observed, in-doubt, and reconciled. The conclusion is stated as guidance — the
emergency control is cancellation, not policy, and the two differ because
cancellation terminates the work along with its authority — and the missing
mechanism is described with its cost: re-deciding every unconsumed
authorization against the new generation would break the pinning property that
makes replay exact, so it must be an explicit event superseding a pinned
decision, not a silent re-evaluation.

### Theory claims confirmed sound

- The crash taxonomy — `Prepared`, `Started`, `Observed` or `InDoubt`,
  `ProviderLost`, never auto-redispatch, `Reconciled` reachable only from
  `InDoubt` — is implemented, tested at crash windows, and accurately described.
  The refusal to guess is maintained even where it costs liveness.
- Protocol closure is *stronger* than the prose: an ownership-scoped certificate
  embedded in the immutable node and validated against the owning request's
  terminal state, revision, and terminal-reason hash
  (`scheme/nom/context.sls:504`), so it is constant time and stays sound while
  unrelated cells wait. This deserves to be in THEORY.md and is not.
- Fold activation mechanics are exactly as described: source digest over anchor,
  ordered nodes, frontier and head; active-path re-proof; covered-pin digest;
  bounded rebase that supersedes without rewriting; CAS on the observed head.
- Cells genuinely are not relabeled subagents: no manager holds a private plan,
  the join is data, and conservation and generation pinning are both tested.
- Trust ordering holds — the compiler cannot emit a lineage segment in the
  `system` role.
- Replay does not inherit hashtable order; entity iteration goes through a
  sorted canonical table (`scheme/nom/domain.sls:568`).
- N4's disposition is the one REVIEW.md row backed by a test that enforces its
  claim rather than illustrating it.

## Backbone findings

From the core state-machine review of `reducer.sls`, `store.sls`, `runtime.sls`,
`sqlite.sls`, `domain.sls`, and `base.sls`.

### BONE-1 — the canonical reader runs before the canonical bounds (High)

`read-canonical` (`scheme/nom/base.sls:153`) bounds the encoded string to 1 MiB,
then calls `(read port)`, and only afterwards applies the node, depth, and
4096-digit limits. The reader is the allocator and honors compact exponent
syntax, so the digit bound is enforced only after the bignum exists. Measured on
this host: a stored `datum` of `#e1e1000000` (11 bytes) costs 333 ms,
`#e1e8000000` costs 5.9 s, `#e1e32000000` costs 42.5 s, and `#e1e999999999`
(13 bytes) had not finished after 120 s. The S4 regression case
(`scheme/store-tests.ss:227`) uses a 1 MiB string, which the length precheck
catches in 3 ms, so it never exercises the reader.

Corrupting one stored event wedges `open-store` indefinitely through
`load-batches` (`scheme/nom/store.sls:210`). The same reader is reached from two
live ingress paths: `parse-service-request` (`scheme/nom-cli.ss:694`) on every
`nom serve` protocol line, where a 13-byte line wedges the session runtime and
the surrounding guard catches conditions rather than non-termination; and
`artifact-text/linked` (`scheme/nom/provider.sls:483`) on artifact text, which
is tool output and provider content. Chez's reader also accepts record syntax,
datum labels, and `#!` directives before `canonical-datum?` can reject them.
Cycles are correctly rejected.

**DONE.** `read-canonical` no longer calls Scheme's reader. `parse-canonical`
(`scheme/nom/base.sls`) is a recursive-descent parser over exactly the output
grammar of `write` restricted to canonical values, and every bound is checked
against the encoded text before the corresponding value is built: the integer
digit limit applies to the scanned numeral, node and depth limits apply as the
parse descends, and the only numeric syntax recognized is `-?[0-9]+`, so no
input has a decoded size that is not bounded by its encoded size. Record
syntax, datum labels, `#!` directives, vectors, quotation, characters, radix
and exactness prefixes, ratios, decimals, and bar-quoted symbols are now
refused at the grammar rather than downstream. The byte-exact
re-serialization check is unchanged and still decides canonical form.

Evidence: `canonical-exponent-rejected-promptly` in `scheme/base-tests.ss`
asserts elapsed time, because eventually producing the right answer is what
the defect already did — the repaired path rejects `#e1e999999999` in 2.2 us,
while the same input against the pre-repair library was still running when a
25 s external timeout killed it. `canonical-write-grammar-round-trip` decodes
`canonical-string` output for every ASCII scalar, the escape-bearing symbols,
and nested structure, and the syntax and non-canonical-spelling batteries
assert the narrowed grammar. Decode throughput is unchanged (20,000 decodes
of a representative 293-byte event: 173 ms before, 176 ms after; the
re-serialization check dominates both).

### BONE-2 — a rejected bind leaks its statement and keeps the fence (High)

`sqlite-execute!` and `sqlite-query` placed `bind-all!` in the **before** thunk
of `dynamic-wind`. A raise there never enters the dynamic extent, so the after
thunk does not run and the `sqlite3_stmt` is never finalized. Because
`sqlite-close!` uses `sqlite3_close_v2`, close returns `SQLITE_OK` and defers
destruction until outstanding statements are finalized, so the connection keeps
the `PRAGMA locking_mode = EXCLUSIVE` fence the store installs
(`scheme/nom/store.sls:144`) and the session file stays unopenable for the life
of the process while every close reports clean shutdown.

Reachable in band: `store-submit!` (`scheme/nom/store.sls:753`) validates schema
as a positive integer with no int64 upper bound, while `canonical-datum?`
permits integers up to 4096 digits, so a rejected parameter converts into
permanent denial of service on the session file.

**DONE.** Binding moved into the body thunk in both `sqlite-execute!` and
`sqlite-query`, so the after thunk always runs and the statement is always
finalized. Evidence: `fence-released-after-rejected-bind` in
`scheme/sqlite-tests.ss`, which opens a file-backed database, installs the
fence, provokes an out-of-range bind, closes, and then requires a second handle
to take a write transaction. Confirmed to fail with `database is locked` against
the unrepaired code and to pass after it.

### BONE-3 — idempotency trusts the client's input id (High)

`nom_inputs` (`scheme/nom/store.sls:62`) is keyed `PRIMARY KEY(session_id,
input_id)` with no unique constraint on `input_digest`, and the digest is only
ever compared against the row already found under that input id
(`binding-matches?`, `scheme/nom/store.sls:587`). Two inputs identical in
identity, schema, and payload but differing in input id are both accepted. The
reducer's second line of defense collapses for the same reason: `client.sls:66`
derives message, request, work, continuation, and provider ids from the input
id, so the duplicate-domain-identifier check (`scheme/nom/reducer.sls:709`) is
keyed on the value the retry regenerates. Demonstrated end to end: identical
user text under two input ids produced two user messages, two work requests, two
work attempts, two provider attempts, and `verify` reported the history valid —
correctly, since it is well formed.

The exposure is not uniform. `send`, `respond`, and `steer` mint fresh
input-derived domain ids and double-apply. `grant`, `deny`, `cancel`, `unpin`,
and `retry-fold` carry pre-existing entity ids, so the reducer's state machine
rejects the repeat and they are naturally idempotent. `react` and `pin` depend
on the caller. Driver-minted ids are sound: `derived-id` is SHA-256 over a
canonical structured preimage with a domain tag. This is the store-side half of
TUI-10 and the two should be repaired together.

**DONE**, jointly with TUI-10, TUI-6, TUI-17, and TEST-1; they are one defect
seen from five places. The store's guarantee was never wrong -- `store-submit!`
applies an input id at most once and `binding-matches?` refuses a reuse under
different content -- but nothing could reach it, because the client had no way
to learn what became of an id and so minted a fresh one on every attempt.

Three repairs:

1. *The backbone can be asked.* `client-input-status` (`scheme/nom/client.sls`)
   projects the durable input binding as `(input-status ID applied DIGEST
   RESULT SEQUENCE)` or `(input-status ID absent)`, exposed as the
   `input-status` service command (`scheme/nom-cli.ss`). The payload is
   deliberately not projected; a caller resolving its own submission needs only
   whether it landed.
2. *The client keeps the key.* `Submission` (`src/harness.rs`) carries the
   request together with its input id, and `App::in_doubt` (`src/app.rs`) holds
   a submission whose reply was lost. No new intent is submitted until it is
   settled: `u` asks `input-status` and either reports the input applied or
   re-issues the identical request under the identical id.
3. *A broken exchange is not a refusal.* `RequestError` separates `Refused`
   (the backbone answered; nothing was applied) from `Broken` (no answer; the
   outcome is unknown). Only a refusal may discard the id.

Evidence in `tests/service.rs`, which is also the repair for TEST-1:
`resubmitting_an_input_id_applies_it_once` (status `duplicate`, head and chat
length unchanged), `reusing_an_input_id_for_different_content_is_refused`,
`input_status_distinguishes_applied_from_absent`, and
`a_dead_service_is_replaced_on_the_next_request`; plus `input-status-applied`,
`input-status-absent`, and `reused-input-id-does-not-move-the-head` in
`scheme/runtime-tests.ss`.

### BONE-4 — a duplicate rejection counts as progress (Medium)

`submission-step` (`scheme/nom/runtime.sls:390`) classifies both `accepted` and
`duplicate` as progress. `commit-rejection!` durably records rejections under
the input id with the head unchanged, so re-submitting that id returns
`duplicate` carrying the rejection. Any ready obligation whose delivery is
rejected is therefore never consumed, stays in `ready-obligations`, is
re-selected, re-submits under its stable driver id, gets `duplicate`, is scored
as progress, and `runtime-drive-until-blocked!` spins to its 10,000-step bound.
Rejecting delivery paths exist at `reducer.sls:3630`, `3688`, `3923`, `4085`,
and `4631`. Latent related trap: `allowed-obligation-kinds`
(`scheme/nom/domain.sls:629`) lists `apply-verification` and `generate-fold`,
which appear in neither `drive-obligation!` nor `deliver`'s dispatch; they are
never constructed today, so this is a dead allowlist rather than a live bug.

**DONE.** The classification is repaired: `submission-step` now scores
`accepted` and `duplicate` as progress only when the recorded result is not a
rejection. The status alone cannot decide it, because the distinction lives in
the result -- a first rejection arrives as status `rejected` and was already an
error; only its duplicate wore a successful-looking status.

The evidence is `duplicate-rejection-stops-the-driver` and the checks around it
in `scheme/runtime-tests.ss`. Confirmed to fail against the unrepaired
classification, and to fail in the shape the finding describes: the driver
returns `drive-limit` rather than `drive-stopped`, having spun through every
step it was allowed.

What made this hard to reach for three earlier attempts is worth recording,
because the obstacle was not where it looked. Poisoning the driver's input id
ahead of it is right, and possible at all only because driver ids are derived
rather than random -- which is also exactly why the real defect repeats forever
instead of resolving on the next attempt. But `binding-matches?`
(`scheme/nom/store.sls:615`) compares the stored identity as well as the
payload, so a poison submitted through `runtime-submit!` -- which submits as the
local principal -- can never be a duplicate of anything the runtime submits. It
answers `idempotency-conflict`, which was already an error before the repair.
The earlier reading blamed the payload alone and concluded the branch needed a
rejecting delivery path; that was the wrong conclusion from a real observation.

The branch is reachable without touching any of the guarded paths at
`reducer.sls:3630`, `3688`, `3923`, `4085` and `4631`, and without corrupting
anything. `store-submit!` is exported, so a test can submit under the runtime's
own identity, with the payload `drive-internal!` computes, under the id
`driver-id` derives, *before the obligation exists*. The reducer rejects it
honestly with `unknown-obligation`; `commit-rejection!` leaves the head where it
was, so the event numbering the obligation id derives from is undisturbed; and
when the driver arrives it recomputes those bytes exactly and is handed the
stored rejection under status `duplicate`. `apply-provider-next` is the delivery
used because its payload carries the clock, and the test runtime's clock is
constant -- so byte-identical recomputation is not an assumption but an
observable.

The obligation id is discovered, not hardcoded. One session runs as an oracle to
the point where the delivery is ready; a second session with the same session id
in its own store replays the same script, and the driver is checked to arrive at
the same obligation. Divergence fails that check rather than silently leaving
the poison under an id nothing will ever deliver.

The alternative -- exporting `submission-step` to test the classification
directly -- was rejected as widening the library's interface for a test, and did
not turn out to be necessary.

The related trap is closed rather than left alone. `allowed-obligation-kinds`
(`scheme/nom/domain.sls`) listed `apply-verification` and `generate-fold`, which
appear in neither `drive-obligation!` nor `deliver`'s dispatch; both are
removed, and the list carries the rule it is now checked against. Nothing
constructed either kind, so no store can hold one and nothing observable
changes — but an allowed-and-undispatched kind is the worse failure of the two.
A rejected kind is a rejection; an allowed one is created durably, cannot be
consumed by any handler, and blocks the driver on `unimplemented-obligation`
permanently. This list is the only place that can refuse it, and refusing at
creation is the only point where refusing is cheap.

### BONE-5 — verification detects corruption, not rewriting (Medium)

`store-verify!` is a real re-derivation: it replays batches, compares canonical
state, recomputes every input digest, compares the outbox projection against the
event projection, and SHA-256-checks every referenced artifact. But every digest
is unkeyed and scoped to a single event, nothing links event *n* to *n-1*, and
`head_sequence` is a plain column. A coordinated truncation across
`nom_events`, `nom_batches`, `nom_inputs`, `nom_outbox`, and `nom_sessions` is
accepted with `verify` reporting valid. The corruption suite
(`scheme/store-tests.ss:186`) only ever mutates a single column, which is
exactly the class a per-row digest catches. Replay verification should be
described as accidental-corruption detection; it is not tamper evidence.

**WONTFIX on the mechanism; the claim is corrected instead.** The finding is
right and its suggested repair does not follow from it.

A hash chain was designed and then abandoned, for a reason worth recording. A
chain detects insertion, reordering, and deletion from the middle -- all of
which replay already catches, because they change the derived state or break the
batch indices. Against the case actually reported, a coordinated suffix
truncation, a chain has nothing to compare its final value against: the head it
would be checked against lives in the same database and the attacker rewrote it
too. Adding a schema migration and a per-event column to catch classes that are
already caught, while missing the one that is not, is a net loss.

The general form: every digest here is unkeyed and every anchor lives in the
file being attested. Anyone who can write the file can recompute all of them, so
a consistently rewritten history verifies clean *by construction*. This is not a
gap in the implementation, it is what verification-from-inside can be.

Closing it needs an anchor the writer does not control -- a head signed by a key
held elsewhere, an external witness recording head sequences over time, or
append-only storage. Each is a decision about where trust lives, and none is a
change to `store-verify!`.

So the repair is to stop implying otherwise. `store-verify/unlocked!` now states
what it checks, states that it is not tamper evidence, and says what would be
required; `README.md` no longer lists `verify-store` under a bare "integrity"
heading.

An experiment worth recording for whoever revisits this: a coordinated
truncation across `nom_events`, `nom_batches`, `nom_inputs`, `nom_outbox` and
`nom_sessions` *was* rejected when tried, but for an incidental reason -- an
artifact integrity check failed on a reference the truncation orphaned. That is
luck, not a guarantee, and it should not be mistaken for the property.

### BONE-6 — assorted (Low to Medium)

`reduce`'s blanket guard (`scheme/nom/reducer.sls:6110`) turns every condition
from any handler into `(rejected invalid-input ...)`, so an internal invariant
break is indistinguishable from a malformed command and is durably recorded as a
user rejection; its irritants are unfiltered, unlike `runtime.sls:843`, so a
non-canonical irritant trips `store.sls:795` and raises out of `store-submit!`
with nothing recorded. `PRAGMA journal_mode = WAL`'s result is discarded
(`scheme/nom/store.sls:140`) where `locking_mode`'s is checked, so a silent
fallback to rollback-journal mode goes undetected. Artifacts are published in a
separate transaction from the events referencing them, which is ordered safely
and leaves only orphaned rows as a space leak. `store-batches` and
`store-input-binding` take no store lock, and `close-store!` does not take the
lock that the artifact and verify paths use; no concurrent caller exists today,
so both are latent.

**DONE**, with the evidence situation stated plainly: all four are defensive,
and none has a trigger reachable from outside the code. The full suite stays
green, which shows no regression, and that is the whole of what the suite shows
here.

(a) The reducer's blanket guard now filters its irritants through
`canonical-datum?`, matching what `runtime.sls` already did. The failure it
prevents is specific: a non-canonical irritant tripped the canonical check in
`store-submit!` and raised out of the submission with *nothing* recorded, so an
internal error became total loss of the input rather than a durable rejection. I
probed every malformed command shape at the input boundary looking for one that
produces a non-canonical irritant and found none -- handlers pass values drawn
from the payload, which is canonical by construction. The filter therefore
guards an internal invariant break, which cannot be produced without breaking
the code. A store test that appeared to cover it was written and then removed,
because it passed a raw lambda rather than `reduce` and so never met the guard
at all.

The imprecision itself is *not* fixed: a broken internal invariant is still
reported as `invalid-input`, indistinguishable from a malformed user command.
Separating them means classifying every condition every handler can raise, and a
wrong classification is worse than the blanket.

(b) `journal_mode = WAL` has its result checked the way `locking_mode` already
did. SQLite answers with the mode actually in force and can decline -- a
read-only directory or an unsupported filesystem leaves rollback-journal mode
silently in place, which is a durability posture the rest of the store assumes
it has.

(c) `store-batches`, `store-input-binding` and `close-store!` take the store
lock. `store-input-binding` is the one that stopped being hypothetical:
`client-input-status` made it reachable from the service loop, which is exactly
the kind of caller the original note assumed did not exist yet. `close-store!`
without the lock hands a mid-query thread a closed connection, which is a
use-after-free in the bindings rather than a clean error.

(d) Artifacts published in a separate transaction from the events referencing
them: confirmed as described. The ordering is publish-then-reference, so a crash
between them leaves an unreferenced artifact row and never a reference to a
missing artifact. Left alone deliberately.

### BONE-7 — the service reads a request line unbounded (High)

Found on 2026-07-31, after the ledger was otherwise closed, by asking what the
`nom serve` side of the line protocol enforces. TUI-9 bounded the client's read
and write; nothing had looked at the server's.

`service-reader` called `(get-line input)`. `read-canonical` does bound its
input — a mebibyte, checked twice, before and after encoding — but it is handed
a string that already exists, so the bound only ever applied to input that was
going to terminate anyway. A client that sends bytes and no newline is never
refused, because nothing has decided anything about the line yet.

Measured rather than argued: 100 MB with no newline in it took `nom serve` from
its baseline to **3.0 GB resident**, roughly thirty times the bytes sent, and
still climbing when the probe stopped. The multiplier is Chez accumulating
decoded characters. What dies at the end of that is the process holding the
exclusive write lease, killed by the OOM killer — the same abrupt death the
durability sweep exists to survive, arrived at from the inside and reachable by
one client that stops writing newlines. A buggy client or a truncated pipe gets
there without trying.

**DONE.** The bound moved to where the line is read. `read-service-line` counts
as it goes and stops at `canonical-byte-limit`, so the reader can refuse a line
before allocating it. An overlong line answers
`(response #f error "request line exceeds the protocol byte bound")` and the
reader drains to the next newline rather than closing: an overlong line is the
same kind of protocol violation as an unparseable one, which already answers
with an error and carries on, and draining allocates nothing — a client that
never sends a newline now gets a busy reader instead of a growing one.

Re-measured after the change: 500 MB with no newline held at 255 MB resident
and flat, and the service answered the next well-formed request normally.

Evidence in `scripts/test-tui.sh`: two mebibytes with no newline, the bound
message, then a `snapshot` that must still be answered — confirmed to fail
against the unbounded reader, which answers with `read-canonical`'s message
instead, having already allocated the line.

The queue behind the reader had the same shape and is bounded with it. One line
was now capped; how many lines could be waiting was not, so a client that
pipelines faster than the loop dispatches still grew the process by up to a line
bound per request. `service-enqueue!` now waits at 64 rather than refusing:
stopping the reader lets the pipe fill and the writer block, which loses nothing
and adds no error the client would have to understand. It cannot deadlock — the
main loop pops before doing anything else on every iteration and never needs a
new request to make progress, so a full queue is always one that is about to
drain. Measured with 300 pipelined requests: all 300 answered, 35 MB resident.

### BONE-8 — a filename that is not UTF-8 defeats the git-state digest (High)

Found on 2026-07-31 by running the tool adapters against a deliberately hostile
workspace, one of the three boundaries `TODO.md` recorded as never having had an
adversarial pass.

A filename is bytes, and nothing requires those bytes to be valid UTF-8.
`utf8->string` does not refuse an invalid sequence — it substitutes U+FFFD — so
two distinct paths can decode to one string. `nul-separated-paths` decoded
`git ls-files -z` output that way, and the decoded name went straight back to
`git hash-object --stdin-paths`.

Measured. A workspace holding both `bad\xff` and a genuine `bad<fffd>` hashed
the second file twice and never observed the first. `git-state-digest` returned
`6390c3cf94a1…` before and after `bad\xff` was rewritten from `AAA` to
`TOTALLY DIFFERENT CONTENT` — byte-identical across a change to the tree. That
digest is what `apply-patch` consumes as `base_tree`, an exact statement that
the tree is the one the model saw, so the precondition could be satisfied by a
tree that had changed underneath it.

Where no such twin exists the failure was already loud: `hash-object` cannot
open the substituted name, git exits 128, and git-status fails. So only the
collision case was silent, and only the collision case was wrong.

**DONE.** Each path is decoded from its own byte range and the decode must
reproduce those bytes. A workspace whose names do not round-trip now loses
git-status rather than getting a digest that does not mean what it says, which
is the treatment `untracked-content-state` already gave newline-bearing paths.
Making such a workspace *work* would mean carrying paths as bytes through
`run-git`'s input; that is an enhancement, not this fix.

Evidence in `scheme/tools-tests.ss`, immediately after the existing
`git-state-binds-untracked-content` check whose guarantee this defeated —
confirmed to fail against the unrepaired decode, where the digest computes
instead of refusing.

### BONE-9 — the listing names a file that cannot be addressed (Medium)

The same lossy decode on the way out. `list-files` reported `bad\xff` as
`bad<fffd>`, a path that resolves to nothing — or, where a genuine `bad<fffd>`
also exists, resolves to the wrong file and reports *that* file's kind. A
directory whose name did not decode was reported as `other` and silently not
recursed into, hiding its whole subtree.

Such a name cannot be addressed at all: every path these adapters accept is a
Scheme string, and encoding one back produces different bytes. There is no
argument to `read_file` that reaches the file.

**DONE.** The entry is reported as `unrepresentable`, carries the real bytes as
hex, and is built with a `:` so `workspace-path?` refuses it — the model cannot
echo it back and get a proposal that validates. Directory entries are now
carried as raw bytes and decoded once at the point that has to decide.

The rest of the hostile-workspace sweep found nothing: a FIFO, a dangling
symlink, a mode-000 file and a symlinked directory component are each refused,
the FIFO by `O_NONBLOCK` plus a regular-file check on the already-open
descriptor rather than on a re-resolved path. A newline-bearing filename is
reported verbatim and is harmless — `write` escapes it, so it cannot break the
newline-delimited service protocol.

### BONE-10 — a JSON number is converted before it is bounded (High)

Found by asking what the provider HTTP boundary enforces against a hostile
server. The parser's depth (256) and node (10000) bounds count decoded values,
which does not bound the work any one value costs.

`string->number` is the allocator, so a bound applied to the decoded number runs
after the expense. Converting a decimal integer to an exact bignum takes time
quadratic in its digit count: measured at 8 ms for 10k digits, 657 ms for 100k,
and 65 s for 1M.

Reachable through the production byte-to-domain path, not a synthetic one. A
well-formed OpenAI response whose `prompt_tokens` carried 500k digits is a
~500 KB body — far inside the 16 MiB default `NOM_PROVIDER_RESPONSE_MAX` —
and `json-read-bytes` spent **16 s** on it. `optional-usage-integer` then
discarded the value as out of range, so the entire cost bought nothing. At the
full response bound that extrapolates to hours of pegged CPU inside the process
holding the exclusive write lease, in a region with no cancellation check.

**DONE.** The encoded spelling is bounded at 4096 characters before conversion —
the same limit, for the same reason, as the canonical parser's
`canonical-integer-digit-limit`, which BONE-1 introduced against this exact
shape. The 500 KB body now fails in 3 ms. The worst case still admitted, a full
16 MiB body of maximum-length numbers, measures 5.3 s.

### BONE-11 — the binary-artifact guards could never fire (Medium)

`artifact-text` and `artifact-preview` each wrap a decode in a guard whose
handler produces a compact summary: `[binary artifact sha256=… bytes=…]` and the
client's `(binary …)` form. Neither handler could ever run, because
`utf8->string` substitutes U+FFFD instead of raising, so the decode always
"succeeded".

The effect is that a binary artifact — a `read-file` on a PNG, say — was decoded
into replacement characters and inlined into the prompt at one character per
byte, where the design intended a few dozen characters. That is billed context
spent on nothing, and the client rendered the same mush.

**DONE.** `utf8->text` in `(nom base)` decodes through a transcoder with
`error-handling-mode raise`, and both sites use it. `(nom json)` already built
the same transcoder for the same reason — SEC-13 — and does not import
`(nom base)`, so the two stay separate. Evidence in
`scheme/provider-cache-tests.ss` pins a PNG header into a compiled prompt and
requires the placeholder in the request body; confirmed to fail against
`utf8->string`.

### BONE-12 — contention is diagnosed twice, differently (Low)

Found during the live DeepSeek session by running `nom status` in a second
terminal while a drive was running, which is the first thing an operator does.

A writer holds the store under `locking_mode = EXCLUSIVE` with
`busy_timeout = 0`, so every other process fails at open, including a read-only
one. That posture is deliberate and is the reason `nom serve` exists. The
diagnosis was not. The read path answered

    (error "SQLite operation failed"
           ("PRAGMA journal_mode = WAL" 5 5 "database is locked"))

while the write path answered the identical contention with `session is held by
another nom writer`.

**DONE.** SQLITE_BUSY and SQLITE_LOCKED are translated at open into a domain
error naming the remedy. The predicate lives in `(nom sqlite)`, which owns the
irritant layout it reads. The pre-existing `exclusive-session-writer` check
accepted any condition at all, which is why the leak survived it; the new check
pins the message.

### BONE-13 — a tool result is estimated at its envelope (High)

Found on 2026-08-01 by the first session in which nom was pointed at its own
source. See BONE-14 for the run.

`make-tool-node` recorded `token-estimate` as the length of the receipt
envelope. The envelope is a canonical `(effect-receipt …)` datum of a few
hundred bytes that *links* the tool's output as a separate artifact, and
`artifact-text/linked` splices that output into the same context segment when
the prompt is rendered. So a `read-file` returning 60 KB was accounted at the
size of its paperwork.

Every reader of the field is a bound:

- `pending-fold-pressure`'s at-rest arm and `select-fold-source` compare the
  path total against the fold trigger. Short numbers say there is nothing worth
  folding.
- `bounded-prefix` caps a fold source at `source-bytes`. Short numbers mean a
  source that measures 10 KB can be ten times that once rendered, so a fold —
  if one ever fired — could itself compile past the window. **This half was not
  repaired by the first fix and an earlier revision of this entry wrongly said
  it was.** `bounded-prefix` reads `node-byte-estimate`, a *second* size measure
  that returned the cited artifact's length and never consulted
  `token-estimate` at all. Two measures for one node, and the one bounding the
  fold source was the short one. Both now read the same field.

Measured from the live store: fourteen context nodes summing **10,750 bytes**
of estimate produced a request that compiled to **171,855 bytes** against a
119,808-byte usable window. `validate-provider-capacity!` caps the static half
at the fold trigger (59,904), so at least 111,951 of those bytes came from
nodes accounted at 10,750 — a tenfold under-report, and much worse per node.

**DONE**, in two passes. `make-tool-node` now takes the receipt's output
artifact and adds its length. `reducer-tests.ss` puts a 4,096-byte output behind
a 12-byte envelope and pins the estimate at 4,108; against the unrepaired
reducer the same check reports 12. Counting the link over-counts a file read
twice, since the renderer emits a placeholder the second time — the safe
direction for a bound.

`node-byte-estimate` was found in the second pass, while checking whether a
fold could actually run before spending money on one. It now returns
`token-estimate` too, and `context-tests.ss` pins a three-node source of 20-byte
estimates and 3-to-5-byte artifacts against a 40-byte bound: two nodes fit, and
the unrepaired version admits all three.

That repair exposed a wedge underneath it. `bounded-prefix` stops at the first
node that would exceed the source bound, so once the bound is honest, a source
bound smaller than one segment means a single full-size tool result at the head
of the candidates yields an *empty* prefix — and the fold reports nothing
foldable, permanently, however long the history grows. The shipped defaults were
exactly this shape: `NOM_FOLD_SOURCE_BYTES` was 48,000 against a segment limit
of 65,536. `validate-provider-capacity!` now refuses a route configured that
way, and the default is 96,000.

### BONE-14 — context growth inside one request is unbounded and unrecoverable (High)

Found on 2026-08-01. The task was an ordinary one: audit the `scheme/` tree for
a named bug class and write the findings to a file. Sixteen drive steps, three
provider calls, seventy tool calls, and then the work cell finished `failed`:

    (finish-work failure
      (provider-result …
        (failed (compile
          (compile-error
            ("compiled request exceeds usable context window"
             (171855 119808)))))))

No `audit.md` was written. `nom status` records the failure; the `chat`
projection shows the user's question and nothing else — no answer, no
indication that anything went wrong. $0.04 spent for silence.

Three things compose into this:

1. **Per-segment bounds do not compose into a cumulative one.**
   `route-segment-limit` caps a single tool result at `min(65536, trigger)` —
   59,904 bytes under the defaults. Nothing caps how many such results one
   request may accumulate. Two maximal ones exceed the whole usable window.

2. **The fold cannot fire inside a request, by construction.**
   `protocol-boundary-closed?` requires the node's closure certificate to name
   a *terminal* work-request, because folding a node a live continuation still
   depends on would not be sound under replay. So no node produced during a
   request is ever foldable. Confirmed in the log: zero `protocol-closed #t`
   nodes across 281 events. `compile-pressure` correctly detected the pressure
   — it measures real serialized bytes — and `select-fold-source` then returned
   `(fold-unavailable no-protocol-closed-source)` every time.

3. **The backstop is fatal.** The window check in `compile-provider-request!`
   is an `ensure`, so it raises, and `drive-compile!` turns it into
   `compile-failed!` → `finish-work … failure`. Under delegation `child-failure`
   would propagate it to every waiting parent.

BONE-13 was found underneath this and is fixed, but fixing the accounting does
not fix this: with honest numbers the fold now *sees* the pressure and still has
no closed prefix to fold. The two are independent.

**DONE.** `route-context-allowance` is what the context path may carry. It
subtracts the three things that share the compiled request with the path and
are not counted in it: the static half, already pinned at or below the fold
trigger by `validate-provider-capacity!`; the turn the model is about to write,
bounded by the output limit; and the one segment that can still arrive after
the last check passed, bounded by the segment limit. A route too small to hold
a request of its own maximum shape reports zero, meaning no enforceable
ceiling — test routes are built that way and real ones are not, because the
65536 cap on the segment limit binds long before it.

A tool-bearing response against a full path becomes a corrective turn rather
than a tool call. That is deliberately *not* a proposal-level refusal: handing
the model an ordinary tool result leaves it free to propose another, and
nothing in that loop reduces the context that caused the refusal, so the cell
spins until its budget is gone. This was observed, not reasoned about — the
first version of the repair refused proposals, and the architecture suite
stopped terminating. Through the corrective path the model is told once per
turn out of a supply of four, and the cell ends with
`(context-exhausted used allowance)` on the record if it never answers.
Answering, asking and delegating are ungated, so the way out is always open.

The window default also moved from 128,000 to 400,000 bytes. It was a token
figure wearing a byte's units: a live request measured 3.65 bytes per token, so
128,000 bytes guarded about 35k tokens of a 128k-token model, and the audit
that opened this finding died at a quarter of the model's real capacity.

Evidence: `architecture-tests.ss` drives a route whose 32,928-byte allowance one
65,536-byte tool result overruns. Without the check the same scenario reads the
same file until the driver gives up; without the segment term in the allowance
the composition check fails outright. Re-running the original audit live gave
`(finish-work … failure (context-exhausted 147383 122176))` after exactly four
corrective turns, store verified at 354 events.

Rejected alternatives, recorded so they are not re-proposed: silently eliding
the oldest tool results at render time discards evidence and fragments the
prefix cache from the front, and it is the same silent-repair failure that
`8efe513` had just removed from `search-files`; relaxing the closure certificate
so the fold can run mid-request breaks the property that makes replay sound;
and correcting the *compile* overrun rather than preventing it cannot work,
because a correction recompiles the same oversized context and so never reaches
the model — the correction has to happen while the request can still be sent.

### BONE-15 — a refused fold stops the drive (High)

Found on 2026-08-01 by the first live run of an in-request fold. The fold was
selected, the request extended its own source while the request was being
submitted, and `request-fold` came back
`(rejected fold-source-stale (invalid rebase-bound-exceeded))`.
`submission-step` classifies a rejected submission as a driver error,
`step-progress?` says an error is not progress, and
`runtime-drive-until-blocked!` stops — **with a ready `validate-proposal`
obligation still waiting**. The session halted because an optimisation running
beside it was refused.

Between requests this could not happen. Nothing appends while a summary
generates, so the source was never stale, so a fold rejection was never
observed on this path.

**DONE.** `schedule-fold!` skips a refused fold and falls through to the ready
obligation, re-deriving a source next step. The drive advances every step, so
this is not the spin `submission-step` was written to catch, and a
deterministically rejected source is held off by `next-fold-attempt` rather
than re-requested immediately.

### BONE-16 — an in-request fold loses the race against its own request (High)

Opened 2026-08-01, immediately after BONE-15 was fixed and the same audit was
run again. The drive now completes cleanly — 31 steps, idle, no driver error —
and the work still ends `(context-exhausted 149418 122176)`. One fold was
requested from an 11-node source and ended `superseded`, reason
`rebase-bound-exceeded`.

The cause is sequencing, not a bound. A fold's summary is generated by a
provider round trip; against a real endpoint that is seconds. The request that
the fold is trying to relieve keeps running tools throughout, and every result
is another node the fold must rebase. `validate-fold-source` refuses when the
descendants after the source head exceed `rebase-bytes` (`rebase-nodes`, then
16, was removed in BONE-19), and two tool results clear the byte bound on their
own. Raising the bound from
16,000 to 96,000 did not change the outcome and would not: it moves the race
rather than settling it. Between requests there are no descendants at all,
which is why the mechanism looked sound for as long as it only ran there.

**DONE.** A lineage stops growing while its own fold generates, and only that
lineage. `select-ready` now computes `folding-lineages` — folds in `generating`
whose provider attempt is still `started` — and holds back the two obligation
kinds that would extend the history being compacted: `effect-dispatch` on the
session lineage, and `compile-provider-request` for a held lineage other than
the fold's own turn. Nothing is cancelled and nothing is lost: turns and effects
already in flight still land and are still rebased, and a held obligation is
taken on the step after the summary arrives. Requiring the provider to be
unobserved is what makes the hold safe — a settled provider has a completion
queued and a crashed one is answered by `spawn-operation!`'s failure path, so
the hold is always owed a completion and cannot outlive the fold.

The turn half is not an optimisation. A cell already over its allowance cannot
get anything from a turn except a `context-exhausted` refusal, and each refusal
spends one of the four corrections it is given; observed here, a cell burned all
four and failed with its own rescue still in flight.

This contradicts the comment in `nom/runtime.sls` that "a fold is an
asynchronous continuation, not a stop-the-world phase". That comment is kept and
extended rather than deleted: it remains true of everything except the two steps
that extend the lineage being folded. The cost is one provider round trip of
latency, paid only by a request that has outgrown its allowance and would
otherwise not finish at all.

Recorded so it is not mistaken for a tuning problem: the architecture suite's
existing in-request fold scenario passes and cannot catch this. Its callback
adapter is synchronous, so nothing is ever appended while a summary generates
and the race does not exist in-process. That is the same shape as the defect
this session opened with — a mechanism verified in isolation and unreachable,
or here unfalsifiable, in the composition that matters. The two new scenarios
therefore use a provider that *holds its round trip open* and reports whether
anything landed behind it. Both halves are separately load-bearing: break the
dispatch hold and `no-tool-result-lands-while-a-summary-is-written` fails
(`#t` vs `#f`); break the turn hold and
`a-cell-does-not-spend-its-corrections-waiting-for-a-fold` fails (`failed` vs
`completed`).

### BONE-17 — a refused fold wedges folding for the rest of the session (High)

Found on 2026-08-01 while building the BONE-16 regression scenarios, by
instrumenting the fold submission path. `schedule-fold!` submitted the fold
request under `(driver-id runtime 'request-fold fold-id)`. That id is stable
across attempts, but the payload is not: besides the source it carries the
causal frontier and the clock, and both move. `store-submit!` binds an input id
to a hash of its payload, so a second submission under the same id is
`idempotency-conflict` — permanently. And because a refused fold leaves no
entity behind, the next step re-derives the same source and re-submits under the
same bound id, forever.

Nothing surfaced. BONE-15's fix is precisely to skip a refused fold so the drive
keeps advancing, so the rejection was swallowed every step. The visible symptom
was a session that folded once, was refused, and then ran to `context-exhausted`
with the fold trigger long past — which is exactly what the last live audit
did, and what was read at the time as BONE-16 alone.

**DONE.** The id now covers what the payload carries:
`(driver-id runtime 'request-fold fold-id (fold-source-digest source) now)`.

One correction to the account above, which does not change the fix: the part of
the payload that moves is the clock, inside the retry spec. The causal frontier
is not in the store's input digest at all. Either one alone is enough to make
the payload disagree with a fixed id.

**Covered** (`77ee889`), after a period recorded here as not covered. Breaking
the fix used to leave every suite green, because the defect needs a clock that
moves — under the constant clock the rest of the suite runs on, the re-submitted
payload is byte-identical and the store answers `duplicate` rather than
`idempotency-conflict` — and an input id known before the drive reaches it.

Three sessions supply both. An oracle folds and the id is read off the event
that created the fold. A control runs the same script in its own store and must
fold under that same id, since `driver-id` derives from the session id rather
than the database; that check is what makes the third run evidence rather than
coincidence. The third occupies the id with a submission the reducer rejects
honestly — the head is unchanged, and nothing on the submission path reads the
clock, so every step up to the first fold is the step the oracle took — and then
must still fold, under a fresh id. Reverting the id to `(driver-id runtime
'request-fold fold-id)` fails `an-occupied-id-does-not-wedge-folding-for-the-
session` with 0 folds for 1.

### BONE-18 — a history can have no legal fold split point (High)

Found on 2026-08-01 by the live audit re-run (`auto13`) that was meant to be
end-to-end evidence for BONE-16. It is not that evidence. **No fold was
requested at all**, and the cell burned all four corrections on
`(context-exhausted 177488 122176)` before answering with an empty message and
no `audit.md`.

The fold was discovered every step — pressure present, route present, trigger
122,176, no active fold, and `select-fold-source` returning a source. The
submission was refused on the spot:

```
DISC     trigger=122176 path=177520 source-trigger=122176 source=ok
SCHED    latest=#f next=#t
FOLDSTEP (driver-error request-fold rejected
           (rejected fold-source-stale (invalid rebase-bound-exceeded)))
```

`latest=#f` matters: this is the *first* attempt, so it is not BONE-17 and not
a retry. And it is not BONE-16 either — the tail was already over the bound
before the fold was ever requested, so holding it still during generation
cannot help.

The cause is arithmetic, and it is visible in the node list. Fifteen nodes,
177,520 estimated bytes, of which only three are protocol-closed — at index 4
(11,574 cumulative), index 12 (177,488), and the terminal verification node.
A fold must split at a closed node, `max-source-bytes` bounds what is left of
the split, and `max-rebase-bytes` bounds what is right of it. Both defaults are
96,000:

| split | source | vs `source-bytes` 96,000 | tail | vs `rebase-bytes` 96,000 |
|---|---|---|---|---|
| node 4 | 11,574 | fits | 165,946 | **blown** |
| node 12 | 177,488 | **blown** | 32 | fits |

Neither legal split point is legal. Everything the source bound refuses to
swallow becomes the tail the rebase bound refuses to carry, so the two bounds
partition the history between them and a closed node has to land in the window
where both are satisfied. Here the closed nodes are 165,914 bytes apart,
because one turn issued five parallel `read-file` calls of 41,044, 37,667,
19,401, 36,558 and 28,863 bytes and nothing is closed until the turn ends.

This is why raising `rebase-bytes` six-fold during the BONE-16 investigation
"changed nothing" in one session and would have fixed this one: the two
sessions fail on opposite sides of the same partition. A single constant cannot
be right for both.

**DONE.** The bounds were the wrong shape, not the wrong size.

The third item of the original sketch is **done** (`7c6a01f`): the refusal is no
longer silent. `runtime-blockers` recomputes selection and validation — both are
pure functions of state — and a drive that stalls under fold pressure now prints
the route, how far past its trigger it is, the path size, and either the reason
no source could be selected or the reason the one selected was refused, with the
source and tail measured against the two bounds. Nothing about this needed
instrumenting; the report a stalled drive already emits simply was not asked.

The first item of the sketch is **wrong**, and checking it is what corrected it.
`max-rebase-bytes` is not a work bound — it is the right-hand half of the
configuration-time proof that the post-fold context fits the window
(`post-fold-envelope` in `validate-provider-capacity!` is
`candidate + rebase-bytes + 256·rebase-nodes + 2048`, since BONE-19 removed
`rebase-nodes`: `candidate + rebase-bytes + rebase-bytes/8 + 2048`). Dropping it
would remove
that proof, and it would not have fixed `auto13` anyway: splitting at node 4
leaves 166 KB against a 122 KB allowance, so the very next turn is refused again
and the following fold finds the same 163 KB turn still unsplittable.

#### The arithmetic, stated exactly

Let `S` = `max-source-bytes`, `R` = `max-rebase-bytes`, `P` = path bytes at fold
time, and `T` = the largest history one turn can put between two consecutive
split points. A split at a closed node whose prefix is `p` needs `p ≤ S` and
`P − p ≤ R`, so a legal split exists only if some closed node falls in
`[P − R, S]`. Closed nodes are at most `T` apart, so that window is guaranteed
to contain one exactly when it is at least a whole turn wide:

> **`S + R ≥ P + T`**, and since `P` is bounded by the ceiling a request is
> refused at plus the turn already in flight when it was crossed:
> **`S + R ≥ ceiling + 2T`**.

At the shipped window this is `96,000 + 96,000 = 192,000` against
`122,176 + 2T`. `T` is unbounded today — nothing caps how many tool calls one
turn may make — but even at one call per turn `T = 65,536 + 8,192 = 73,728` and
the requirement is `269,632`. **The shipped route misses it by more than the
whole of `max-source-bytes`.** `auto13` is not bad luck; the configuration was
never foldable in general, and it happened to work until a turn landed in the
wrong place.

#### The repair

**DONE** (`b6ca75e`). `route-segment-limit` was the fold trigger capped at
64 KB — one tool result could be half the usable context, which is what made a
turn wider than both fold bounds put together. It is now *solved* from the
inequality rather than guessed. Substituting the allowance
(`usable − trigger − output − segment`, itself a function of the quantity being
solved for) into `S + R ≥ ceiling + 2T` and solving for equality gives

```
segment = (S + R − (usable − trigger) − output) / (2·calls − 1)
```

clamped to 64 KB and to the headroom that keeps the allowance positive. Sized
this way the guarantee holds by construction, and `validate-provider-capacity!`
now checks it rather than trusting it: a route whose fold bounds are too small
for its window is refused at startup instead of folding for a while and then
stopping.

A turn is bounded in calls as well — `route-turn-call-limit`, fixed at two,
because the segment budget divides by `2n − 1` and the cost of raising it is
paid in how much of a file one call may return. The excess is dropped at decode
time and the recorded assistant turn is projected to the calls that were
answered, so it never advertises a call with no result; refusing the whole
response would keep batch atomicity but spend one of the cell's four
corrections on a provider behaviour no correction changes.

Shipped route, before and after:

| | segment | allowance | turn | `S + R` | needs |
|---|---|---|---|---|---|
| before | 65,536 | 122,176 | ≥ 73,728 | 192,000 | 269,632 |
| after | 32,768 | 154,944 | 73,728 | 302,400 | 302,400 |

The cost is the one the reshaping was always going to charge: a single
`read-file` returns at most 32 KB instead of 64 KB. Two calls to a turn, so a
turn's reach is unchanged.

Test routes were resized to hold their *previous* segment limits, so their
scenarios are otherwise untouched. The two 32,768-byte-window families move to
131,072 with a 1/8 fold ratio — at that scale it is the only way to keep a
15,872-byte segment, because a 32 KB window cannot carry a 16 KB segment and
still fold.

Both halves are load-bearing, verified by breaking each: dropping the call
bound fails `a-turn-takes-only-the-calls-its-route-can-fold` (3 vs 2), and
mis-solving the segment limit makes the capacity check refuse `route:fold` at
startup with `fold bounds admit a history with no legal split`.

### BONE-19 — the fold's node bounds partition what they cannot measure (High)

Found on 2026-08-01 by the live audit re-run (`auto14`) that was meant to be
end-to-end evidence for BONE-18. It is not that evidence either, though it does
confirm the byte half: `nom init` passed the new capacity check, and in the
refusal below both byte bounds sit at less than half their limit, where in
`auto13` one or the other was blown at every candidate split.

```
(fold (route "route:coding") (size 228648) (trigger 154944) (path 160674 71)
      (refused rebase-bound-exceeded
               (source 67394 (limit 150000))
               (tail   93280 (limit 152400))
               (rebase 41    (limit 16))))
```

83 drive steps, no `audit.md`, one unsettled reservation, $1.06 spent — three
times `auto13`, because the byte repair let the session keep running instead of
dying at the ceiling. The new fold diagnostic shipped with BONE-18 named the
cause in one line; that is what it was for.

`fold-limits` carried a node count beside each byte bound, and those counts
partition a path's node count exactly as the byte bounds partition its bytes.
The BONE-18 arithmetic applies unchanged with `S` = `max-source-nodes`,
`R` = `max-rebase-nodes`, `P` = path nodes and `T` = nodes in a turn: a split at
a closed node with prefix `p` needs `p ≤ S` and `P − p ≤ R`, so the two must sum
past the path. Shipped they were 32 and 16 against a 71-node path. The source
took 30 and stopped one node short of its cap; the tail was the remaining 41,
against 16.

#### Why this one is not solved but deleted

The byte inequality was made total by *solving* `route-segment-limit` from it,
which works because bytes per turn are bounded by the route: a turn is at most
`calls` results of at most `segment` bytes. There is no equivalent for nodes.
Nothing bounds how many nodes a turn emits — a node is a message or a result,
not a quantity of anything — and no function of a byte budget yields a node
count, because nodes may be arbitrarily small. A node bound can therefore be
raised but never justified, and every value of it has a history that defeats it.

So the counts are gone rather than resized. Bytes are what a context window
holds; the counts were a proxy for bytes, and a proxy that duplicates a bound
already stated exactly can only be wrong in one direction. `fold-limits` is now
four fields: `(fold-limits source-bytes candidate-bytes covered-pins
rebase-bytes)`. `bounded-prefix` stops on bytes, `validate-fold-source` refuses
on tail bytes, and `NOM_FOLD_SOURCE_NODES` and `NOM_FOLD_REBASE_NODES` no longer
exist.

#### What the counts were actually load-bearing for

One thing, and it had nothing to do with folding: `validate-provider-capacity!`
charged per-node serialization framing — role, author, provenance — at 256 bytes
times the node bound, inside `source-envelope` and `post-fold-envelope`. With no
node bound that term has no factor. It is now charged against the byte budget
instead, at an eighth of it, which is the same 256 bytes at a 2 KB average node
and degrades gracefully where a cap refused outright. That check gates route
configuration at startup and can never refuse a fold, so a wide allowance costs
nothing at run time and a narrow one would cost a startup failure.

#### The repair

**DONE** (`cef3087`). Both halves are covered, verified by reinstating each cap
and watching a named check fail:

| reinstated | check | observed |
|---|---|---|
| source cap of 32 in `bounded-prefix` | `a-source-is-not-bounded-by-how-many-nodes-carry-those-bytes` | 32 for 203 |
| rebase cap of 16 in `validate-fold-source` | `a-rebase-is-not-bounded-by-how-many-nodes-carry-those-bytes-either` | `invalid` for `valid` |

The rebase cap is the one that mattered: with it reinstated, all 18 suites pass.
Nothing in the backbone covered the dimension that killed a live session, which
is why the fix ships with the coverage rather than after it. A third check,
`but-a-rebase-is-still-bounded-by-the-bytes-themselves`, holds the surviving
byte bound in place so that deleting a bound cannot quietly become having none.

Still owed: a live re-run. `auto14` refuted `auto13`'s repair the way `auto13`
refuted BONE-16's, and there is no reason to believe this one is different until
a session folds end to end.

### BONE-20 — the pin bound is the node bound where narrowing cannot help (Medium)

Found by review rather than by a live run, which is the first of this family
that was. BONE-19 asked what else in the fold path is a count standing in for
bytes, and `fold-limits` had one field left that was: `max-covered-pins`,
shipped at 128. Over that count, `select-fold-source` returns
`(fold-unavailable covered-pin-bound)`.

What makes it worse than the node bounds rather than better is that the fold
cannot even negotiate with it. A node bound could in principle be met by
choosing fewer nodes. `covered-pins` counts every active pin whose target is a
node in the source **or** `(global)`, and a global pin is covered by every
source there is:

```scheme
(or (and (pair? target) (eq? (car target) 'node) ... (member (cadr target) node-ids))
    (and (pair? target) (eq? (car target) 'global)))
```

So above the cap the answer is the same for every source the selector could
possibly build. Folding is off for the rest of the session, and no history the
session accumulates can turn it back on. Only `nom unpin` can.

It is at least visible, unlike BONE-19: `fold-blocker` reports a non-`fold-source`
selection as `(unselectable (fold-unavailable covered-pin-bound))`. That is the
BONE-18 diagnostic work paying for itself on a defect written before it.

#### Why deleting it loses nothing

The count was standing in for the bytes those pins add to a prompt, and those
bytes are already bounded — earlier, and against the real window rather than a
guess. `runtime-submit!` intercepts `pin` (with `initialize` and
`revise-configuration`), applies it to a candidate state, and runs
`validate-provider-capacity!` on that state before the input becomes durable:

```scheme
(when (and (pair? payload)
           (memq (car payload) '(initialize pin revise-configuration)))
  ... (validate-provider-capacity! (runtime-store runtime) candidate))
```

Pins are nonfoldable static context, so they are charged against the fold
trigger itself — the strictest bound in the file. An unaffordable pin is
refused at the moment someone pins it, when they can still choose a smaller
one, rather than silently disabling compaction later. And covered pins are a
*subset* of the pins that check measures, so deleting the count leaves their
bytes bounded by a strictly tighter argument than the one being removed.

That preflight is also the only place a pin can reach: `client.sls` is the
whole external mutation surface and every entry point in it goes through
`runtime-submit!`. The internal `runtime-submit-as!` calls are driver-generated
inputs, none of them pins.

#### The repair

**DONE** (`6b205c1`). `fold-limits` is three fields — source, candidate, rebase
— and `NOM_FOLD_COVERED_PINS` is gone.

The count had no test anywhere, so the suite was green before the deletion and
green after it, exactly as with BONE-19's rebase cap.
`a-fold-is-not-refused-for-how-many-pins-it-carries` puts two hundred active
global pins on a foldable path and asserts a source is still selected;
reinstating the cap fails it with `covered-pin-bound`. The byte half was already
covered by `oversized-nonfoldable-pin-rejected` and `rejected-pin-not-durable`,
which is what made the deletion safe to make.

### BONE-21 — a source bound that holds a segment but cannot reach a split point (Medium)

Also found by review, in the check BONE-18 added. `validate-provider-capacity!`
required `max-source-bytes` to be at least `route-segment-limit`, reasoning that
a source bound under one maximal tool result yields an empty `bounded-prefix`
and nothing foldable however long the history grows.

Right worry, wrong unit. The prefix is only useful as far as its last
protocol-closed node, and closed nodes are one whole **turn** apart, not one
segment — `route-turn-limit` is `calls * segment + output`, several times a
segment. Between the two units is a band of routes that admit every node they
are offered and still stop short of the first node the fold could cut at. The
symptom is `no-protocol-closed-source` on every fold for the life of the
session, with every byte bound sitting well inside its limit — BONE-19's
signature with a different cause.

The split-window check does not cover it, and cannot. It proves a closed node
falls in `[path - rebase, source]` once the path is long enough for that window
to be a turn wide; the case here is the window `[0, source]`, a path shorter
than the rebase bound, where reaching the first closed node is the entire
requirement. Worse, `route-segment-limit` is *solved* from the window, so the
window holds with equality for any bounds at all — it constrains
`source + rebase` and never the source alone. Two independent conditions that
look like one.

The band is reachable. `route:unreachable-split` in the cache suite sits in it:
window 400000, output 20000, source 100000, rebase 250000. Its segment limit is
46666, so it holds a whole segment twice over; its envelopes fit its window with
room; its split window is satisfied (350000 against 349998, the equality the
solution guarantees). Its turn is 113332, and its source bound stops 13332 bytes
short of it.

#### The repair

**DONE** (`e54df5d`). The floor is `route-turn-limit`, which subsumes the
segment floor, and the message says what it is about:
`fold source bound cannot reach the first split point`.

Shipped defaults reach it with room — 150000 of source against a 128340-byte
turn — and the margin is what an output limit spends: the source bound covers
the turn for any output limit up to 122600 bytes. No test route needed resizing,
so the stronger floor rejects only misconfigurations.

`policy-tests` pins each condition separately, because the point is that they
are independent: `a-turn-is-several-segments-wide`,
`this-route-holds-a-whole-segment`, `and-satisfies-the-split-window`,
`but-does-not-reach-the-first-split-point`, and
`the-shipped-route-reaches-its-first-split-point`.
`route-that-cannot-reach-a-split-point-rejected` checks the enforcement through
the real preflight; reverting the floor to `route-segment-limit` fails it.

Worth recording about the suite rather than the code: **none of
`validate-provider-capacity!`'s five refusals had a test that identified it**.
`undersized-configuration-revision-rejected` was the only capacity coverage, and
it uses a route undersized every way at once, so it says some check fired and
never which. The whole startup proof BONE-18 rests on was resting on that.

### Backbone properties confirmed sound

- **Append atomicity.** Input binding, batch row, all events, all outbox
  mutations, and the head compare-and-swap happen inside one `BEGIN IMMEDIATE`
  with `sqlite-changes` asserted equal to one on both the outbox update and the
  head CAS, under `synchronous = FULL`. There is no window in which events exist
  without their binding or without the head advance.
- **Replay determinism.** Wall-clock is externalized into the durable payload at
  the point of capture, so replay never re-reads a clock. Event and obligation
  ids are positional rather than gensym or eq-hash. Hash tables appear only
  where the result is subsequently sorted or where iteration order cannot
  escape. No filesystem or environment read occurs on the replay path.
- **One-shot continuations.** Doubly enforced: `deliver` rejects
  `duplicate-delivery` for an already-consumed obligation, and independently
  `apply-payload` hard-fails on a non-`ready` obligation, with the SQL-side
  `UPDATE ... WHERE state='ready'` asserting exactly one row changed. Because
  `apply-batch` runs before the SQL transaction, a stale consumption aborts with
  zero database effect. The reviewer could not construct a double delivery.
- **Late terminal evidence.** `provider-terminal` records
  `late-provider-evidence` as a fact rather than applying a second continuation,
  and `apply-grant` consumes a redundant obligation as
  `approval-grant-suppressed`.
- **Durable start before external launch.** The dispatchers commit `start-*`,
  re-read state to confirm the entity reached `started` or `running`, and only
  then spawn. A crash in the gap leaves a started entity with no live handle,
  which recovery resolves to lost or in-doubt.
- **The S3 and S6 races are closed, partly for a reason REVIEW.md does not
  state.** `spawn-operation!` registers live before forking, and
  `enqueue-completion!` removes-live and appends-completion under one queue-lock
  acquisition, so there is no live-to-completion gap. Close and recover require
  both an empty live set and an empty completion queue. That live-set check, not
  the drive lock, is what protects the verifier thread, which publishes
  artifacts directly on the store rather than through the drive-lock-taking
  publish path.
- **No lock-order inversion.** Every observed nesting is drive-to-store,
  drive-to-queue, or effect-to-store; nothing acquires the store lock and then a
  runtime lock. `launch-effect!` releases the effect lock before its error path
  runs, so the publish in that path cannot invert.
- **The cross-process single-writer fence works.** A second `open-store` is
  rejected in about 1 ms while the first holds the file and succeeds immediately
  after the holder dies — except under BONE-2, now repaired.
