//! End-to-end tests against a real `nom serve`.
//!
//! Every other test in this crate stops at the parser: the client's own
//! request path, the process it spawns, and the wire between them were never
//! exercised together, and no test had ever sent a request that changes
//! durable state. These do, because the properties that matter here --
//! idempotency across a retry and recovery from a dead service -- are
//! properties of the pair, not of either side alone.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use nom_tui::app::{App, ComposeKind, Composer};
use nom_tui::harness::{Applied, Call, Harness, InputStatus, Reply, RequestError, Submission, Waited};
use nom_tui::model::{PendingItem, PendingKind};

fn repository() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn scratch(name: &str) -> PathBuf {
    static COUNTER: AtomicU32 = AtomicU32::new(0);
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let directory = std::env::temp_dir().join(format!(
        "nom-service-test-{}-{name}-{unique}",
        std::process::id()
    ));
    let _ = fs::remove_dir_all(&directory);
    fs::create_dir_all(&directory).expect("create scratch directory");
    directory
}

/// A `nom` executable for the client to spawn. The repository builds the CLI
/// as a Chez program rather than a binary, and the provider and cost settings
/// belong to the child rather than to this process, so both go in a wrapper
/// instead of into a shared environment that parallel tests would race on.
fn nom_executable(directory: &Path) -> PathBuf {
    let root = repository();
    let path = directory.join("nom");
    fs::write(
        &path,
        format!(
            "#!/bin/sh\n\
             export NOM_INPUT_MICROS_PER_MILLION=0\n\
             export NOM_CACHE_READ_MICROS_PER_MILLION=0\n\
             export NOM_CACHE_WRITE_MICROS_PER_MILLION=0\n\
             export NOM_OUTPUT_MICROS_PER_MILLION=0\n\
             export NOM_FIXED_MICROS_PER_REQUEST=0\n\
             export NOM_VERIFICATION=none\n\
             export NOM_PROVIDER_MODE=scripted\n\
             export NOM_SCRIPT='((answer \"Completed by the client test.\"))'\n\
             exec chez --libdirs {root}/scheme --program {root}/scheme/nom-cli.ss \"$@\"\n",
            root = root.display()
        ),
    )
    .expect("write nom wrapper");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("make wrapper executable");
    path
}

/// Open the session, retrying while the wrapper is `ETXTBSY`.
///
/// These tests run concurrently in one process, and each writes its own
/// wrapper script. A `fork` in one test inherits the still-open write
/// descriptor of another test's wrapper, and executing a file that any process
/// holds open for writing fails with `ETXTBSY`. The window closes as soon as
/// that child `exec`s, so a short retry is the whole fix; it is a property of
/// running these tests together, not of the client.
fn initialize(harness: &Harness, workspace: &Path) -> Result<String, String> {
    let mut attempts = 0;
    loop {
        match harness.initialize(workspace, "model:test") {
            Err(error) if error.contains("Text file busy") && attempts < 50 => {
                attempts += 1;
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
            outcome => return outcome,
        }
    }
}

fn chez_available() -> bool {
    Command::new("chez")
        .arg("--version")
        .output()
        .map(|output| output.status.success())
        .unwrap_or(false)
}

fn opened_session(name: &str) -> Option<(Harness, PathBuf)> {
    if !chez_available() {
        eprintln!("skipping {name}: chez is not on PATH");
        return None;
    }
    let directory = scratch(name);
    let workspace = directory.join("workspace");
    fs::create_dir_all(&workspace).expect("create workspace");
    let harness = Harness::new(
        nom_executable(&directory),
        directory.join("nom.sqlite3"),
        format!("session:{name}"),
    );
    initialize(&harness, &workspace).expect("initialize session");
    Some((harness, directory))
}

fn press(app: &mut App, code: KeyCode) {
    app.handle_key(KeyEvent::new(code, KeyModifiers::NONE));
}

fn sent(input: &str, text: &str) -> Submission {
    Submission::Send {
        input: input.to_owned(),
        text: text.to_owned(),
        kind: "coding".to_owned(),
    }
}

/// The client can change durable state, and the change is visible in the
/// snapshot it reads back through the same service.
#[test]
fn a_mutating_request_reaches_the_backbone() {
    let Some((harness, _directory)) = opened_session("mutate") else {
        return;
    };

    let empty = harness.snapshot().expect("snapshot before sending");
    harness
        .submit(&sent("input:one", "Exercise the client."))
        .expect("send accepted");
    let after = harness.snapshot().expect("snapshot after sending");

    assert!(
        after.head > empty.head,
        "sending must advance the head: {} then {}",
        empty.head,
        after.head
    );
    assert!(
        after.chat.len() > empty.chat.len(),
        "the sent message must appear in chat"
    );
}

/// The property the whole idempotency repair rests on: re-issuing the identical
/// request under the identical input id applies it once. A client that cannot
/// rely on this has no safe way to recover from a lost reply, which is what
/// made it mint a fresh id and apply one intent twice.
#[test]
fn resubmitting_an_input_id_applies_it_once() {
    let Some((harness, _directory)) = opened_session("idempotent") else {
        return;
    };

    let submission = sent("input:once", "Say this exactly once.");
    harness.submit(&submission).expect("first send accepted");
    let first = harness.snapshot().expect("snapshot after first send");

    assert_eq!(
        harness
            .submit(&submission)
            .expect("resubmission is answered"),
        Applied::Duplicate,
        "the backbone must name the resubmission a duplicate, not a fresh application"
    );
    let second = harness.snapshot().expect("snapshot after resubmission");

    assert_eq!(
        first.head, second.head,
        "a duplicate input must not advance the head"
    );
    assert_eq!(
        first.chat.len(),
        second.chat.len(),
        "a duplicate input must not produce a second message"
    );
}

/// Reusing an id for different content is a client defect, not a retry, and
/// the backbone says so rather than silently applying either version.
#[test]
fn reusing_an_input_id_for_different_content_is_refused() {
    let Some((harness, _directory)) = opened_session("conflict") else {
        return;
    };

    harness
        .submit(&sent("input:reused", "The first intent."))
        .expect("first send accepted");
    let error = harness
        .submit(&sent("input:reused", "A different intent."))
        .expect_err("a conflicting reuse must be refused");

    assert!(
        matches!(error, RequestError::Refused(_)),
        "a conflict is the backbone's own answer, not a broken exchange: {error:?}"
    );
    assert!(
        error.message().contains("idempotency-conflict"),
        "the refusal should name the conflict: {error}"
    );
    // The transport said `ok` for this exchange. Reading success from that
    // rather than from the submission status is what let a refused input be
    // reported to the operator as durably accepted.
}

/// A client that lost its reply asks what became of the id it used. Without
/// this it cannot tell an applied input from one that never arrived, and
/// guessing either way is wrong.
#[test]
fn input_status_distinguishes_applied_from_absent() {
    let Some((harness, _directory)) = opened_session("status") else {
        return;
    };

    assert_eq!(
        harness
            .input_status("input:never-sent")
            .expect("status for an unused id"),
        InputStatus::Absent
    );

    harness
        .submit(&sent("input:sent", "Something durable."))
        .expect("send accepted");

    assert!(
        matches!(
            harness
                .input_status("input:sent")
                .expect("status for a used id"),
            InputStatus::Applied { .. }
        ),
        "an applied input must report as applied"
    );
}

/// A service that dies must not poison the client. The dead process used to
/// stay in the slot so that every later request failed against the same
/// corpse, which also made the in-doubt query -- the one thing a client needs
/// after a lost reply -- permanently unreachable.
/// A session whose service greets and then exits, until [`heal`] is called.
/// A request against it therefore fails with a lost reply rather than a
/// refusal, exactly as a crashed service would.
fn flaky_session(name: &str) -> Option<(Harness, PathBuf)> {
    if !chez_available() {
        eprintln!("skipping {name}: chez is not on PATH");
        return None;
    }
    let directory = scratch(name);
    let workspace = directory.join("workspace");
    fs::create_dir_all(&workspace).expect("create workspace");
    let real = nom_executable(&directory);
    let session = format!("session:{name}");

    let flaky = directory.join("flaky-nom");
    fs::write(
        &flaky,
        format!(
            "#!/bin/sh\n\
             if [ -f {marker} ]; then exec {real} \"$@\"; fi\n\
             if [ \"$1\" = serve ]; then\n\
             printf '(nom-service 1 \"{session}\")\\n'\n\
             echo 'service died on purpose' >&2\n\
             exit 1\n\
             fi\n\
             exec {real} \"$@\"\n",
            marker = directory.join("recovered").display(),
            real = real.display(),
        ),
    )
    .expect("write flaky wrapper");
    fs::set_permissions(&flaky, fs::Permissions::from_mode(0o755))
        .expect("make wrapper executable");

    let harness = Harness::new(flaky, directory.join("nom.sqlite3"), session);
    initialize(&harness, &workspace).expect("initialize session");
    Some((harness, directory))
}

/// A session whose service greets and then answers nothing, ever, without
/// closing its pipe. The wait `exec`s rather than forking, so the process the
/// client kills is the one holding the pipe open -- a forked child would
/// inherit stdout and keep the reader parked after its parent died.
///
/// This is the shape a hung backbone actually has, and the
/// one the in-loop deadline check cannot see: the reader is parked inside
/// `fill_buf`, where no amount of elapsed time will return it.
fn silent_session(name: &str) -> Option<(Harness, PathBuf)> {
    if !chez_available() {
        eprintln!("skipping {name}: chez is not on PATH");
        return None;
    }
    let directory = scratch(name);
    let workspace = directory.join("workspace");
    fs::create_dir_all(&workspace).expect("create workspace");
    let real = nom_executable(&directory);
    let session = format!("session:{name}");

    let silent = directory.join("silent-nom");
    fs::write(
        &silent,
        format!(
            "#!/bin/sh\n\
             if [ \"$1\" = serve ]; then\n\
             printf '(nom-service 1 \"{session}\")\\n'\n\
             exec sleep 86400\n\
             fi\n\
             exec {real} \"$@\"\n",
            real = real.display(),
        ),
    )
    .expect("write silent wrapper");
    fs::set_permissions(&silent, fs::Permissions::from_mode(0o755))
        .expect("make wrapper executable");

    let harness = Harness::new(silent, directory.join("nom.sqlite3"), session);
    initialize(&harness, &workspace).expect("initialize session");
    Some((harness, directory))
}

fn heal(directory: &Path) {
    fs::write(directory.join("recovered"), b"").expect("mark the service healthy");
}

#[test]
fn a_dead_service_is_replaced_on_the_next_request() {
    let Some((harness, directory)) = flaky_session("reconnect") else {
        return;
    };

    let error = harness
        .submit(&sent("input:lost", "This reply is lost."))
        .expect_err("the exchange must fail");
    assert!(
        matches!(error, RequestError::Broken(_)),
        "a lost reply is not a refusal: {error:?}"
    );
    assert!(
        error.message().contains("service died on purpose"),
        "the service's own diagnostic should be reported: {error}"
    );

    heal(&directory);

    // The same input id, because the client does not know whether the first
    // attempt landed. It did not, so this one applies it -- once.
    assert_eq!(
        harness
            .input_status("input:lost")
            .expect("the replacement service answers"),
        InputStatus::Absent
    );
    harness
        .submit(&sent("input:lost", "This reply is lost."))
        .expect("the retry is accepted by the replacement service");
    assert!(matches!(
        harness.input_status("input:lost").expect("status"),
        InputStatus::Applied { .. }
    ));
}

/// `drive` carries no input id, so a lost reply cannot be settled the way a
/// submission can. Reporting it as a failure and rolling the driver state back
/// is the more expensive of the two ways to be wrong: it leaves the client
/// polling slowly against a session that may well be driving.
#[test]
fn a_lost_drive_reply_leaves_the_driver_assumed_running() {
    let Some((harness, _directory)) = flaky_session("drive") else {
        return;
    };

    let error = harness
        .start_drive()
        .expect_err("the exchange must fail against a dead service");
    assert!(
        matches!(error, RequestError::Broken(_)),
        "a lost reply is not a refusal: {error:?}"
    );
    assert!(
        harness.drive_running(),
        "a drive that may have started must not be reported as not running"
    );
}

/// An unresolved submission is resolved by one query the client can issue
/// itself. Making the operator press a key for it only widened the window in
/// which the rendered snapshot could be missing an input the backbone holds.
#[test]
fn an_in_doubt_input_is_settled_without_a_keypress() {
    let Some((harness, directory)) = flaky_session("settle") else {
        return;
    };

    let submission = sent("input:in-doubt", "Settled by the client itself.");
    let error = harness
        .submit(&submission)
        .expect_err("the first exchange must fail");
    assert!(matches!(error, RequestError::Broken(_)), "{error:?}");

    let mut app = App::new(harness, false);
    app.in_doubt = Some(submission.clone());
    heal(&directory);

    // `tick` is the periodic refresh the render loop drives, and a fresh `App`
    // is already due for one. Nothing here presses a key.
    app.tick();
    app.settle();

    assert!(
        app.in_doubt.is_none(),
        "the periodic refresh must settle an outstanding submission"
    );
    assert!(
        matches!(
            app.harness
                .input_status(submission.input())
                .expect("status after settling"),
            InputStatus::Applied { .. }
        ),
        "settling an input the backbone never received must apply it"
    );
    assert!(
        !app.snapshot.chat.is_empty(),
        "and the refresh that follows must show it"
    );
}

/// The driving flag the header paints must say where it came from. Before
/// any snapshot there is no backbone answer at all; after `drive` the flag
/// is the client's optimistic assumption (see `Harness::start_drive`), and
/// only the next snapshot turns it into the backbone's confirmed state.
#[test]
fn driving_is_unconfirmed_until_a_snapshot_lands() {
    let Some((harness, _directory)) = opened_session("drive-confirmation") else {
        return;
    };

    assert!(!harness.drive_running());
    assert!(
        !harness.drive_confirmed(),
        "no snapshot has landed, so there is no backbone answer yet"
    );

    harness.snapshot().expect("initial snapshot");
    assert!(!harness.drive_running());
    assert!(
        harness.drive_confirmed(),
        "a successful snapshot confirms even a quiescent state"
    );

    harness.start_drive().expect("drive started");
    assert!(harness.drive_running());
    assert!(
        !harness.drive_confirmed(),
        "start_drive sets the flag optimistically; confirmation waits for a snapshot"
    );

    harness.snapshot().expect("snapshot after driving");
    // The scripted provider may already have finished, so the backbone's
    // answer can be either way; what matters is that the flag is now that
    // answer rather than the client's assumption.
    assert!(
        harness.drive_confirmed(),
        "the snapshot carries the backbone's own driver state"
    );
}

/// The backbone accepts a datum only when re-serializing it reproduces the
/// input byte for byte, so the client's writer has to agree with Chez's
/// exactly. `lexpr`'s does not, and the disagreements are not exotic: U+2028
/// passes the composer filter and occurs in text pasted from the web, so a
/// paste was rejected outright as "input is not in canonical form".
///
/// This goes through a real backbone rather than round-tripping in Rust,
/// because a Rust-only round trip would agree with itself whatever it emitted.
#[test]
fn awkward_scalars_survive_the_canonical_boundary() {
    let Some((harness, _directory)) = opened_session("scalars") else {
        return;
    };

    // Every scalar Chez treats specially, plus U+2029, which it deliberately
    // leaves alone -- a writer that escaped both would fail just as surely as
    // one that escaped neither.
    let mut text = String::from("paste:");
    for scalar in 1u32..=0x1F {
        text.push(char::from_u32(scalar).expect("control scalar"));
    }
    text.push_str("\u{7F}\u{85}\u{2028}\u{2029}\"\\ ok");

    harness
        .submit(&sent("input:scalars", &text))
        .expect("the backbone must accept every scalar its own writer emits");

    let snapshot = harness.snapshot().expect("snapshot after sending");
    assert!(
        snapshot.chat.iter().any(|message| message.text == text),
        "the text must come back byte-identical, not repaired"
    );
}

/// A refusal must hand the operator's text back. Losing it is the worst
/// possible response to a refusal: the input they need in order to correct and
/// resend is exactly what gets discarded, and the longer it was the more that
/// costs. A lost reply deliberately does *not* restore it -- that submission
/// may already be durable, and retyping it would be a second intent.
#[test]
fn a_refused_prompt_is_returned_to_the_composer() {
    let Some((harness, _directory)) = opened_session("refusal") else {
        return;
    };

    let mut app = App::new(harness, false);
    app.request_refresh();
    app.settle();

    // Reacting to a message that does not exist is refused by the backbone.
    // The composer is opened directly rather than through the react key,
    // because that key targets the selected message, which does exist.
    app.composer = Some(Composer::new(ComposeKind::React {
        message_id: "message:does-not-exist".to_owned(),
    }));
    for character in "worth not losing".chars() {
        press(&mut app, KeyCode::Char(character));
    }
    press(&mut app, KeyCode::Enter);
    app.settle();

    assert!(
        app.status.contains("refused"),
        "the steer should have been refused: {}",
        app.status
    );
    let composer = app
        .composer
        .as_ref()
        .expect("a refused prompt must be returned to the composer");
    assert_eq!(composer.text, "worth not losing");
}

/// `cancel` acts on a scope the client picks itself, unlike `send` and `steer`
/// where the backbone supplies it. With one parentless scope the pick is
/// correct; with several it is arbitrary, and cancelling an arbitrary scope is
/// worse than not cancelling at all.
#[test]
fn cancel_refuses_an_ambiguous_root_scope() {
    let Some((harness, _directory)) = opened_session("ambiguous") else {
        return;
    };

    let mut app = App::new(harness, false);
    app.request_refresh();
    app.settle();
    assert!(
        !app.snapshot.root_scope.is_empty(),
        "the session should have a root scope"
    );

    app.snapshot.root_scope_ambiguous = true;
    press(&mut app, KeyCode::Char('x'));

    assert!(
        app.composer.is_none(),
        "an ambiguous root scope must not open a cancel composer"
    );
    assert!(
        app.status.contains("more than one root scope"),
        "and must say why: {}",
        app.status
    );
}

/// The client's write bound is the protocol's, so a request too large to be
/// legal is refused here rather than sent. That distinction matters: once the
/// bytes are on the pipe the outcome is unknown and the client must treat a
/// certain rejection as an in-doubt submission.
#[test]
fn an_oversized_request_is_refused_before_it_is_sent() {
    let Some((harness, _directory)) = opened_session("oversized") else {
        return;
    };

    let huge = "x".repeat(2 * 1024 * 1024);
    let error = harness
        .submit(&sent("input:huge", &huge))
        .expect_err("a request past the protocol bound must not be sent");

    assert!(
        matches!(error, RequestError::Refused(_)),
        "refusing before the write means the outcome is known: {error:?}"
    );
    assert!(
        error.message().contains("protocol bound"),
        "and should say what it exceeded: {error}"
    );

    // The service is still usable, which is the point of refusing rather than
    // writing and letting the backbone tear the connection down.
    harness
        .submit(&sent("input:after", "still working"))
        .expect("the session survives a refused oversized request");
}

/// A projection the backbone has stopped confirming is a record of what was
/// once true, not a description of what is. It stays on screen -- it is still
/// the best information available -- but the decision keys must stop acting on
/// it, because the approval it shows may already have been resolved.
#[test]
fn a_failed_refresh_marks_the_projection_stale() {
    let Some((harness, directory)) = opened_session("stale") else {
        return;
    };

    let mut app = App::new(harness, false);
    app.request_refresh();
    app.settle();
    assert!(!app.stale, "a successful refresh is not stale");
    let head = app.snapshot.head;

    // A harness whose executable does not exist cannot refresh, which is the
    // simplest honest way to reach the failure path.
    let mut broken = App::new(
        Harness::new(
            directory.join("no-such-nom"),
            directory.join("nom.sqlite3"),
            "session:stale".to_owned(),
        ),
        false,
    );
    broken.snapshot = app.snapshot.clone();
    broken.request_refresh();
    broken.settle();

    assert!(
        broken.stale,
        "a failed refresh must mark the projection stale"
    );
    assert_eq!(
        broken.snapshot.head, head,
        "and must retain the projection rather than blanking it"
    );
}

/// Staleness disarms the decision keys. The item is still painted and still
/// selected; what changed is that it is no longer evidence.
#[test]
fn a_stale_projection_disarms_the_decision_keys() {
    let Some((harness, _directory)) = opened_session("disarm") else {
        return;
    };

    let mut app = App::new(harness, false);
    app.request_refresh();
    app.settle();

    // An approval that is armed exactly as a real frame would arm it: present
    // in the projection, selected, and painted last frame.
    app.snapshot.pending = vec![PendingItem {
        id: "approval:whatever".to_owned(),
        kind: PendingKind::Approval {
            execution_digest: "digest:whatever".to_owned(),
        },
        summary: "write-file".to_owned(),
        detail: Vec::new(),
    }];
    app.pending_selected = 0;
    app.rendered_pending = Some("approval:whatever".to_owned());

    app.stale = true;
    press(&mut app, KeyCode::Char('g'));
    assert!(
        app.status.contains("stale"),
        "a decision on a stale projection must be declined and say why: {}",
        app.status
    );
}

/// Raw mode disables ISIG, so Ctrl-C reaches the client as a key rather than a
/// signal. Nothing matched it, so the one thing every terminal user reaches for
/// when a program stops responding did nothing -- and this client blocks on the
/// backbone, so "stops responding" is a state it genuinely reaches.
#[test]
fn control_c_quits_from_anywhere() {
    let Some((harness, _directory)) = opened_session("interrupt") else {
        return;
    };

    let mut app = App::new(harness, false);
    app.request_refresh();
    app.settle();

    // From inside a composer, which is where a conditional binding would fail:
    // an escape hatch that depends on which pane has focus is not one.
    press(&mut app, KeyCode::Char('i'));
    assert!(app.composer.is_some(), "the composer should be open");
    app.handle_key(KeyEvent::new(KeyCode::Char('c'), KeyModifiers::CONTROL));
    assert!(app.quit, "Ctrl-C must quit from inside the composer");
}

/// The deadline is checked between reads, so on its own it cannot end a wait
/// that is parked inside one. Killing the service is what returns that read,
/// and this is the property the whole worker-thread arrangement exists for:
/// without a second thread holding the pid there is nothing to kill it with.
#[test]
fn abandoning_a_silent_service_ends_the_wait() {
    let Some((harness, _directory)) = silent_session("silent") else {
        return;
    };

    let ticket = harness.begin(Call::Snapshot);
    assert!(
        matches!(harness.wait(Duration::from_secs(1)), Waited::TimedOut),
        "a service that never answers must time the wait out, not end it"
    );

    harness.abandon();

    let Waited::Reply(answered, reply) = harness.wait(Duration::from_secs(30)) else {
        panic!("abandoning the service must end the parked read");
    };
    assert_eq!(
        answered, ticket,
        "the reply must carry the ticket asked for"
    );
    assert!(
        matches!(reply, Reply::Snapshot(Err(RequestError::Broken(_)))),
        "an abandoned exchange is lost, not refused: {reply:?}"
    );
}

/// The reason the transport moved off the render loop. `tick` is called between
/// frames, so if it waits for the backbone the UI stops drawing -- which is
/// indistinguishable, to the person watching, from a crash.
#[test]
fn a_request_in_flight_leaves_the_client_free() {
    let Some((harness, _directory)) = silent_session("in-flight") else {
        return;
    };

    let mut app = App::new(harness, false);
    app.request_refresh();

    let start = Instant::now();
    for _ in 0..10 {
        app.tick();
    }
    let elapsed = start.elapsed();

    assert!(
        elapsed < Duration::from_millis(500),
        "ten frames against a hung service took {elapsed:?}; the loop is blocking"
    );
    let (label, _) = app
        .working()
        .expect("the header must be able to name what is in flight");
    assert_eq!(label, "refreshing");

    // Keys keep arriving, and are answered, while the request is outstanding.
    press(&mut app, KeyCode::Char('?'));
    assert!(
        app.show_help,
        "a keypress during a request must still be handled"
    );
}
