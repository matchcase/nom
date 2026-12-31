use std::env;
use std::io::{self, IsTerminal};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use crossterm::event::{self, Event, KeyEventKind};
use crossterm::execute;
use crossterm::terminal::{
    EnterAlternateScreen, LeaveAlternateScreen, disable_raw_mode, enable_raw_mode,
};
use nom_tui::app::App;
use nom_tui::harness::Harness;
use ratatui::Terminal;
use ratatui::backend::CrosstermBackend;

#[derive(Debug)]
struct Options {
    cli: PathBuf,
    database: PathBuf,
    session: String,
    initialize: Option<(PathBuf, String)>,
    check: bool,
    auto_drive: bool,
}

/// The store a bare `nom-tui` opens, in the working directory.
const DEFAULT_DATABASE: &str = "nom.sqlite3";

/// The session a bare `nom-tui` opens. A session id is a durable identifier the
/// backbone requires; that is no reason to make someone invent one to look at
/// their first session.
const DEFAULT_SESSION: &str = "session:main";

fn usage() -> &'static str {
    "nom-tui - two-pane client for nom

Usage:
  nom-tui [OPTIONS] [DB [SESSION]]

  DB defaults to ./nom.sqlite3 and SESSION to session:main, so `nom-tui` on its
  own opens the session in the current directory.

Options:
  --nom-cli PATH          nom CLI to invoke
  --init                  initialize the session before opening
  --workspace PATH        workspace for --init; defaults to the current
                          directory
  --model MODEL           model for --init; defaults to $NOM_MODEL
  --check                 parse one snapshot and verify the store; no terminal UI
  --no-auto-drive         accept commands without automatically starting drive
  -h, --help              show this help

Provider and pricing configuration is inherited by each nom command."
}

fn parse_options() -> Result<Option<Options>, String> {
    parse_arguments(env::args_os().skip(1))
}

// `--init` takes no inline operands. It used to accept `[WORKSPACE [MODEL]]`,
// and optional operands in front of the optional positionals make the grammar
// unparseable: `nom-tui --init nom.sqlite3 session:main` read its DB as the
// workspace and its session id as the model, and silently initialized the
// wrong workspace under a bogus model. No heuristic can tell those apart --
// the fix is a grammar in which nothing has to guess: workspace and model are
// named options.
fn parse_arguments(
    arguments: impl IntoIterator<Item = std::ffi::OsString>,
) -> Result<Option<Options>, String> {
    let mut arguments = arguments.into_iter();
    let mut cli = default_cli();
    let mut initialize_requested = false;
    let mut workspace = None;
    let mut model = None;
    let mut check = false;
    let mut auto_drive = true;
    let mut positional = Vec::new();
    while let Some(argument) = arguments.next() {
        match argument.to_str() {
            Some("-h" | "--help") => return Ok(None),
            Some("--nom-cli") => {
                cli = arguments
                    .next()
                    .map(PathBuf::from)
                    .ok_or_else(|| "--nom-cli requires PATH".to_owned())?;
            }
            Some("--init") => initialize_requested = true,
            Some("--workspace") => {
                workspace = Some(
                    arguments
                        .next()
                        .map(PathBuf::from)
                        .ok_or_else(|| "--workspace requires PATH".to_owned())?,
                );
            }
            Some("--model") => {
                model = Some(
                    arguments
                        .next()
                        .and_then(|value| value.into_string().ok())
                        .ok_or_else(|| "--model requires a UTF-8 MODEL".to_owned())?,
                );
            }
            Some("--check") => check = true,
            Some("--no-auto-drive") => auto_drive = false,
            Some(value) if value.starts_with('-') => {
                return Err(format!("unknown option: {value}"));
            }
            _ => positional.push(argument),
        }
    }
    if positional.len() > 2 {
        return Err("expected at most DB and SESSION".to_owned());
    }
    let database = if positional.is_empty() {
        PathBuf::from(DEFAULT_DATABASE)
    } else {
        PathBuf::from(positional.remove(0))
    };
    let session = if positional.is_empty() {
        DEFAULT_SESSION.to_owned()
    } else {
        positional
            .remove(0)
            .into_string()
            .map_err(|_| "SESSION must be UTF-8".to_owned())?
    };
    if !initialize_requested && (workspace.is_some() || model.is_some()) {
        return Err("--workspace and --model only apply with --init".to_owned());
    }
    // Deferred to here because the workspace default is only knowable once the
    // rest of the command line has been read, and the model has no default at
    // all beyond the environment -- there is no honest guess at which model
    // someone meant, and picking one would spend their money to find out.
    let initialize = if initialize_requested {
        let workspace = match workspace {
            Some(workspace) => workspace,
            None => env::current_dir()
                .map_err(|error| format!("could not read the working directory: {error}"))?,
        };
        let model = match model.or_else(|| env::var("NOM_MODEL").ok()) {
            Some(model) if !model.is_empty() => model,
            _ => {
                return Err(
                    "--init needs a MODEL: pass `--model MODEL`, or set NOM_MODEL".to_owned(),
                );
            }
        };
        Some((workspace, model))
    } else {
        None
    };
    Ok(Some(Options {
        cli,
        database,
        session,
        initialize,
        check,
        auto_drive,
    }))
}

fn default_cli() -> PathBuf {
    if let Some(path) = env::var_os("NOM_CLI") {
        return PathBuf::from(path);
    }
    if let Ok(executable) = env::current_exe()
        && let Some(directory) = executable.parent()
    {
        let sibling = directory.join("nom");
        if sibling.is_file() {
            return sibling;
        }
    }
    PathBuf::from("nom")
}

struct TerminalGuard;

/// Restore the terminal from anywhere, at most once.
///
/// `Drop` alone covers the ordinary exit and nothing else. A panic unwinds
/// through it, but the panic message is then written *into* the alternate
/// screen and erased when the screen is left, so the user is returned to a
/// clean prompt with no idea what happened. A signal does not unwind at all, so
/// SIGTERM, SIGHUP and SIGQUIT left the terminal in raw mode on the alternate
/// screen with no way back short of `reset`.
///
/// Both paths therefore call this before doing anything else, and the flag
/// makes the second call harmless -- a panic inside the panic hook, or a signal
/// arriving during unwinding, must not double-restore.
static TERMINAL_ENTERED: AtomicBool = AtomicBool::new(false);

fn restore_terminal() {
    if TERMINAL_ENTERED.swap(false, Ordering::AcqRel) {
        let _ = disable_raw_mode();
        let _ = execute!(io::stdout(), LeaveAlternateScreen);
    }
}

impl TerminalGuard {
    fn enter() -> io::Result<Self> {
        enable_raw_mode()?;
        if let Err(error) = execute!(io::stdout(), EnterAlternateScreen) {
            let _ = disable_raw_mode();
            return Err(error);
        }
        TERMINAL_ENTERED.store(true, Ordering::Release);

        // Leave the alternate screen *before* the default hook prints, so the
        // message lands on the real terminal and survives.
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            restore_terminal();
            previous(info);
        }));

        // A signal does not unwind, so the handler has to do the restoration
        // itself and then exit. Only async-signal-safe work happens here in
        // spirit: two terminal writes and `_exit`.
        for signal in [libc::SIGTERM, libc::SIGHUP, libc::SIGQUIT, libc::SIGINT] {
            // SAFETY: installing a handler for a signal this process does not
            // otherwise handle.
            unsafe {
                libc::signal(
                    signal,
                    handle_fatal_signal as extern "C" fn(i32) as libc::sighandler_t,
                );
            }
        }
        Ok(Self)
    }
}

extern "C" fn handle_fatal_signal(signal: i32) {
    restore_terminal();
    // SAFETY: `_exit` is async-signal-safe and does not run destructors, which
    // is what we want -- the terminal is already restored and anything else
    // would risk running arbitrary code from a signal context.
    unsafe { libc::_exit(128 + signal) }
}

impl Drop for TerminalGuard {
    fn drop(&mut self) {
        restore_terminal();
    }
}

fn run_ui(mut app: App) -> Result<(), String> {
    if !io::stdin().is_terminal() || !io::stdout().is_terminal() {
        return Err("interactive mode requires a terminal; use --check for smoke tests".to_owned());
    }
    // Queued rather than awaited: the first snapshot of a long session is one
    // of the slower requests there is, and making the operator stare at a bare
    // terminal for it is the freeze this loop exists to avoid. The frame is up
    // immediately, saying what it is waiting for.
    app.request_refresh();
    if app.auto_drive {
        app.request_drive();
    }
    let _guard = TerminalGuard::enter().map_err(|error| error.to_string())?;
    let backend = CrosstermBackend::new(io::stdout());
    let mut terminal = Terminal::new(backend).map_err(|error| error.to_string())?;
    terminal.clear().map_err(|error| error.to_string())?;

    while !app.quit {
        app.tick();
        terminal
            .draw(|frame| nom_tui::ui::render(frame, &mut app))
            .map_err(|error| error.to_string())?;
        if event::poll(Duration::from_millis(100)).map_err(|error| error.to_string())?
            && let Event::Key(key) = event::read().map_err(|error| error.to_string())?
            && matches!(key.kind, KeyEventKind::Press | KeyEventKind::Repeat)
        {
            app.handle_key(key);
        }
    }
    Ok(())
}

fn run(options: Options) -> Result<(), String> {
    let harness = Harness::new(options.cli, options.database, options.session);
    if let Some((workspace, model)) = &options.initialize {
        harness.initialize(Path::new(workspace), model)?;
    }
    if options.check {
        let snapshot = harness.snapshot()?;
        let verification = harness.verify()?;
        println!(
            "nom-tui check: head={} chat={} development={} pending={} {}",
            snapshot.head,
            snapshot.chat.len(),
            snapshot.development.len(),
            snapshot.pending.len(),
            verification
        );
        return Ok(());
    }
    run_ui(App::new(harness, options.auto_drive))
}

fn main() {
    // Usage belongs with argument errors and nowhere else. A lease conflict, an
    // unreadable store or a terminal that will not initialize are not mistakes
    // in the command line, and printing the whole flag list under them buries
    // the one line that says what actually went wrong.
    let options = match parse_options() {
        Ok(Some(options)) => options,
        Ok(None) => {
            println!("{}", usage());
            return;
        }
        Err(error) => {
            eprintln!("nom-tui: {error}\n\n{}", usage());
            std::process::exit(2);
        }
    };
    if let Err(error) = run(options) {
        eprintln!("nom-tui: {error}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::OsString;

    fn args(values: &[&str]) -> Vec<OsString> {
        values.iter().map(OsString::from).collect()
    }

    /// The invocation the old grammar silently mangled: DB and SESSION after
    /// --init must stay the positionals, not become WORKSPACE and MODEL.
    #[test]
    fn init_does_not_swallow_the_positionals() {
        let options = parse_arguments(args(&[
            "--init",
            "--model",
            "model:test",
            "nom.sqlite3",
            "session:main",
        ]))
        .expect("parses")
        .expect("not help");
        assert_eq!(options.database, PathBuf::from("nom.sqlite3"));
        assert_eq!(options.session, "session:main");
        let (_, model) = options.initialize.expect("initialize requested");
        assert_eq!(model, "model:test");
    }

    #[test]
    fn workspace_and_model_are_named_options() {
        let options = parse_arguments(args(&[
            "--init",
            "--workspace",
            "/tmp/ws",
            "--model",
            "model:test",
        ]))
        .expect("parses")
        .expect("not help");
        assert_eq!(options.database, PathBuf::from(DEFAULT_DATABASE));
        assert_eq!(options.session, DEFAULT_SESSION);
        assert_eq!(
            options.initialize,
            Some((PathBuf::from("/tmp/ws"), "model:test".to_owned()))
        );
    }

    /// An init option without --init is a mistake worth naming, not ignoring.
    #[test]
    fn init_options_require_init() {
        let error = parse_arguments(args(&["--workspace", "/tmp/ws"]))
            .expect_err("rejects");
        assert!(error.contains("--init"), "unexpected error: {error}");
    }

    #[test]
    fn a_third_positional_is_refused() {
        assert!(parse_arguments(args(&["a", "b", "c"])).is_err());
    }
}
