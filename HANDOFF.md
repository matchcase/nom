# Handoff: guiding a human through using `nom`

Written 2026-07-30 for whichever assistant picks this up next. The human wants
to **use** `nom` hands-on, one step at a time, giving UX commentary after each
step. They explicitly do **not** want more implementation until they have felt
the tool. Read `TODO.md` for parked engineering work; read this for how to run
the walkthrough.

## Working setup — already done, do not redo

A live DeepSeek-backed session exists at `/tmp/nom-test`. One command opens it:

```sh
/tmp/nom-test/nom
```

That wrapper (`/tmp/nom-test/nom`, ~30 lines, read it) sources
`./.env` for `DEEPSEEK_API_KEY`, exports the
provider and price variables, initializes the store on first run, and execs
`dist/nom/nom-tui`. `/tmp/nom-test/nom <cli-args>` reaches the one-shot CLI
against the same store. `/tmp/nom-test` has been deleted once already mid-
session; if it is missing, recreate it from this description.

Verified working end-to-end: `init`, `send`, `drive` against
`https://api.deepseek.com/chat/completions` with model `deepseek-chat`. One real
exchange cost 2757 input / 2 output tokens = 2761 microdollars (~$0.003), and
the driver ran to `idle`.

Prices in the wrapper are **deliberate over-estimates** of DeepSeek's list
rates ($1/M input, $2/M output). Reservations use the most expensive class, so
erring high only over-reserves. Replace with real rates before trusting any
cost figure from that session.

`.env` was not gitignored (two live keys in a git repo); `.gitignore` now
excludes it.

## Rebuilding

Run this from the repository root (`.`) after editing.

```sh
make package-nom
```

`cargo build --release` alone updates `target/release/nom-tui` but **not**
`dist/nom/nom-tui`, which is what the wrapper runs. Use `make package-nom`.

## TUI keys (from `src/app.rs` `handle_key`)

Normal mode:

| Key | Action |
|---|---|
| `i` or `p` | open composer for a new coding prompt |
| `s` | open composer to steer the running work |
| `Enter` | submit the composer; `Esc` cancels it |
| `Tab` / `←` `→` | switch pane (chat / development) |
| `↑` `↓` `k` `j`, PgUp/PgDn, Home/End | move selection in the focused pane |
| `d` | start the driver |
| `u` | refresh now |
| `v` | verify the store |
| `g` | grant the selected approval |
| `n` | deny it (composer for a reason) |
| `a` | answer the selected question |
| `r` | react to the selected message; `-` removes a reaction |
| `x` | cancel the root scope (refuses if ambiguous) |
| `[` `]` | move through pending items |
| `Ctrl-R` | record recovery |
| `?` | help |
| `q` or `Ctrl-C` | quit |

In the composer: `Ctrl-J` inserts a newline, `Ctrl-T` cycles the work kind
(coding / research / verification).

The header shows a spinner and an elapsed-seconds counter whenever a request is
in flight — that indicator is new and unproven, so ask whether it appears.

## How to run the walkthrough

Give **one step at a time** and stop for commentary. Do not dump the whole
sequence. The human is testing usability, so let them guess where things are
rather than pre-announcing every key. Suggested order, already started:

1. Open it, type nothing, describe the panes and header. *(reached; the launch
   failed, see below)*
2. Send a first real prompt with `i`, watch the driver run against DeepSeek.
3. Steer mid-flight with `s`.
4. Answer an approval or question if one appears.
5. `v` to verify the store, `q` to quit, reopen and confirm it resumes.

## UX findings from the human so far — the real output of this session

1. **Setup is overwhelming.** Their words: `nom(-tui)` alone should be enough to
   get started. **Half fixed** (`0fdb1f8`): DB now defaults to `./nom.sqlite3`,
   SESSION to `session:main`, `--init`'s WORKSPACE to the cwd and MODEL to
   `$NOM_MODEL`, so a bare `nom-tui` opens the session here. Still outstanding:
   a first run needs nine environment variables, and under
   `NOM_PROVIDER_MODE=scripted` the five price variables guard nothing, since
   nothing is ever billed.
2. **The UI shows s-expressions.** Raw canonical s-exps leak into the panes.
   Flagged and deferred — "critique for later" — but it is on the list. Find
   exactly where they surface before proposing a fix.
3. **A failed startup printed the full usage text.** **Fixed** (`ea4d473`).
   Every error from `run()` was reported as `nom-tui: {error}\n\n{usage()}`, so
   a lease conflict or terminal failure read as a command-line mistake with the
   real message buried above a wall of flags. Usage now accompanies argument
   errors and nothing else. This is why the launch failure below was
   unreadable; a repeat should now say what actually happened.

## The launch failure, probably resolved

The human ran `/tmp/nom-test/nom`, it failed, and the usage wall meant neither
they nor I learned why. With finding 3 fixed, a repeat should print one legible
line. If it recurs, ask for that line and check:

- `session is held by another nom writer` — a leftover `nom-tui` or `nom serve`
  still holds the POSIX write lease. `pgrep -af 'nom-tui|nom.so|petite'`, then
  kill it. I left exactly this stray process earlier, so it recurs.
- `The cursor position could not be read within a normal duration` — what I hit
  reproducing under `script -qec`, a crossterm probe (`ESC[6n`) with nothing to
  answer it. Probably a pty artifact, but live in an unusual terminal.
- `path does not exist or cannot be resolved` — no store at that path. A patch
  replacing this with an actionable message was written and **declined by the
  human**; do not re-apply it without asking what the objection was.

Reproducing the TUI needs a pty:
`timeout 15 script -qec '/tmp/nom-test/nom' /dev/null 2>&1 | cat -v`

## Standing constraints

- Commit before batch edits; one commit per completed fix, nothing unrelated
  batched in; run `cargo clippy --all-targets -- -D warnings` and the tests
  before committing.
- `cargo test` is green (35 tests, confirmed over three consecutive runs). The
  18 Scheme backbone suites and the packaged tests have not been run since
  TUI-3 landed; `make test` covers all of it.
- Temporary files go in the session scratchpad, never the repo. `/tmp/nom-test`
  is a deliberate exception the human asked for by name.
- Never use `cp` here — it has twice killed the shell (exit 144). Use
  `python3 -c "import shutil; shutil.copyfile(src, dst)"`.
- `/code-review ultra` is user-triggered and billed; an assistant cannot launch
  it.
