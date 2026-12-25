use std::collections::VecDeque;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use unicode_segmentation::UnicodeSegmentation;

use crate::harness::{
    Applied, Call, Harness, InputStatus, Reply, RequestError, SERVICE_DEADLINE, Submission, Ticket,
    Waited,
};
use crate::model::{PendingKind, Snapshot};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Focus {
    Chat,
    Development,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum WorkKind {
    Coding,
    Research,
    Verification,
}

impl WorkKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Coding => "coding",
            Self::Research => "research",
            Self::Verification => "verification",
        }
    }

    fn next(self) -> Self {
        match self {
            Self::Coding => Self::Research,
            Self::Research => Self::Verification,
            Self::Verification => Self::Coding,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ComposeKind {
    Prompt(WorkKind),
    Steer,
    React {
        message_id: String,
    },
    Deny {
        approval_id: String,
    },
    Answer {
        question_id: String,
        await_id: String,
    },
    Cancel {
        scope: String,
    },
}

impl ComposeKind {
    pub fn title(&self) -> String {
        match self {
            Self::Prompt(kind) => format!(" Prompt · {} · Ctrl-T changes kind ", kind.as_str()),
            Self::Steer => " Steer active work ".to_owned(),
            Self::React { .. } => " React with emoji ".to_owned(),
            Self::Deny { .. } => " Denial reason ".to_owned(),
            Self::Answer { .. } => " Answer question ".to_owned(),
            Self::Cancel { .. } => " Cancellation reason ".to_owned(),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Composer {
    pub kind: ComposeKind,
    pub text: String,
    /// Cursor position in grapheme clusters, not chars or bytes. Editing and
    /// rendering both treat a combining sequence or emoji pair as one unit;
    /// indexing by char would land the cursor inside a cluster and let a
    /// backspace peel a combining mark off its base letter.
    pub cursor: usize,
}

impl Composer {
    pub fn new(kind: ComposeKind) -> Self {
        Self {
            kind,
            text: String::new(),
            cursor: 0,
        }
    }

    fn length(&self) -> usize {
        self.text.graphemes(true).count()
    }

    fn insert(&mut self, character: char) {
        let byte = grapheme_to_byte(&self.text, self.cursor);
        self.text.insert(byte, character);
        // The cursor counts graphemes, and the new character may extend the
        // cluster before it -- typing a combining mark after its base letter
        // must not advance the cursor, or a later backspace would land
        // inside the cluster it just created.
        let end = byte + character.len_utf8();
        self.cursor = self.text[..end].graphemes(true).count();
    }

    fn backspace(&mut self) {
        if self.cursor == 0 {
            return;
        }
        let start = grapheme_to_byte(&self.text, self.cursor - 1);
        let end = grapheme_to_byte(&self.text, self.cursor);
        self.text.replace_range(start..end, "");
        self.cursor -= 1;
    }

    fn delete(&mut self) {
        if self.cursor == self.length() {
            return;
        }
        let start = grapheme_to_byte(&self.text, self.cursor);
        let end = grapheme_to_byte(&self.text, self.cursor + 1);
        self.text.replace_range(start..end, "");
    }
}

fn grapheme_to_byte(text: &str, grapheme: usize) -> usize {
    text.grapheme_indices(true)
        .nth(grapheme)
        .map(|(index, _)| index)
        .unwrap_or(text.len())
}

/// Something the client wants of the backbone, together with the context
/// needed to interpret the answer when it comes back.
///
/// Requests are values rather than calls because the client no longer waits for
/// them. One is in flight at a time and the rest queue behind it, so the render
/// loop keeps drawing and keeps reading keys while the backbone is busy.
#[derive(Clone, Debug)]
enum Intent {
    Refresh,
    /// Resolve a submission whose reply was lost, before anything else runs.
    Settle(Submission),
    Submit {
        submission: Submission,
        /// Text the operator typed, handed back if the backbone refuses it.
        restore: Option<Composer>,
    },
    Drive,
    Recover,
    Verify,
}

impl Intent {
    fn call(&self) -> Call {
        match self {
            Intent::Refresh => Call::Snapshot,
            Intent::Settle(submission) => Call::InputStatus(submission.input().to_owned()),
            Intent::Submit { submission, .. } => Call::Submit(submission.clone()),
            Intent::Drive => Call::Drive,
            Intent::Recover => Call::Recover,
            Intent::Verify => Call::Verify,
        }
    }

    /// Whether an unresolved submission must be settled before this runs.
    ///
    /// Everything that mutates does, because a second intent submitted while
    /// the first is in doubt is how one lost reply becomes two durable inputs.
    /// So does a refresh: a snapshot that omits an input the backbone may
    /// already hold is not up to date. Settling itself obviously does not, and
    /// store verification reads nothing the doubt affects.
    fn needs_settlement(&self) -> bool {
        !matches!(self, Intent::Settle(_) | Intent::Verify)
    }
}

/// The one request in flight, and what the client needs to remember about it.
struct Pending {
    intent: Intent,
    ticket: Ticket,
    label: &'static str,
    started: Instant,
    /// Whether the driver was already believed to be running when `Drive` went
    /// out, so the reply can say whether this call is what started it.
    was_driving: bool,
}

pub struct App {
    pub harness: Harness,
    pub snapshot: Snapshot,
    pub focus: Focus,
    pub chat_selected: usize,
    pub development_selected: usize,
    pub pending_selected: usize,
    /// Identity of the selected pending item, so a refresh that reorders or
    /// replaces the list moves the index to follow the item rather than
    /// leaving the index pointing at a different decision.
    pub pending_anchor: Option<String>,
    /// Identity of the pending item painted in the last frame. A decision is
    /// only accepted for this item, so a refresh landing between the frame the
    /// user read and the key they pressed cannot redirect that key onto a
    /// decision they never saw.
    pub rendered_pending: Option<String>,
    pub composer: Option<Composer>,
    pub status: String,
    pub show_help: bool,
    pub quit: bool,
    pub auto_drive: bool,
    /// A submission whose reply was lost. The backbone may or may not have
    /// applied it, so the request is kept verbatim -- input id included -- and
    /// must be resolved before any further intent is submitted. Discarding it
    /// and letting the user try again is what applies one intent twice.
    pub in_doubt: Option<Submission>,
    /// Whether the last refresh failed, leaving the painted projection older
    /// than the session it describes.
    pub stale: bool,
    /// The request the transport is working on, if any.
    pending: Option<Pending>,
    /// Requests waiting their turn. One exchange is in flight at a time, so
    /// the order the operator asked for things in is the order they happen in.
    queue: VecDeque<Intent>,
    last_refresh: Instant,
    ids: u64,
}

impl App {
    pub fn new(harness: Harness, auto_drive: bool) -> Self {
        Self {
            harness,
            snapshot: Snapshot::default(),
            focus: Focus::Chat,
            chat_selected: 0,
            development_selected: 0,
            pending_selected: 0,
            pending_anchor: None,
            rendered_pending: None,
            composer: None,
            status: "opening session…".to_owned(),
            show_help: false,
            quit: false,
            auto_drive,
            in_doubt: None,
            stale: false,
            pending: None,
            queue: VecDeque::new(),
            last_refresh: Instant::now() - Duration::from_secs(10),
            ids: 0,
        }
    }

    /// The operator's "bring me up to date" action.
    pub fn request_refresh(&mut self) {
        self.enqueue(Intent::Refresh);
    }

    /// What the client is waiting on, and for how long. `None` means it is
    /// waiting on nothing, which is what the operator should be able to see at
    /// a glance: a client with no in-flight request is idle rather than stuck.
    pub fn working(&self) -> Option<(&'static str, Duration)> {
        self.pending
            .as_ref()
            .map(|pending| (pending.label, pending.started.elapsed()))
    }

    /// One turn of the render loop's non-drawing half. Nothing here blocks.
    pub fn tick(&mut self) {
        self.drain();
        self.check_deadline();
        let refresh_interval = if self.harness.drive_running() {
            Duration::from_millis(750)
        } else {
            Duration::from_secs(2)
        };
        if self.pending.is_none()
            && self.queue.is_empty()
            && self.last_refresh.elapsed() >= refresh_interval
        {
            // Settling is the same work as refreshing, not extra work asked of
            // the operator: an unresolved input is resolved by one query the
            // client can issue itself, and a snapshot taken while it is
            // outstanding may be missing it. Waiting for a keypress only
            // widened that window.
            self.enqueue(Intent::Refresh);
        }
        self.dispatch();
    }

    /// Run every queued request to completion, blocking on each reply.
    ///
    /// The interactive loop never calls this. It is for callers with no frames
    /// to draw -- `--check`, and tests -- that need the work finished before
    /// they can look at the result.
    pub fn settle(&mut self) {
        self.dispatch();
        while self.pending.is_some() {
            match self.harness.wait(SERVICE_DEADLINE) {
                Waited::Reply(ticket, reply) => self.receive(ticket, reply),
                Waited::TimedOut => self.check_deadline(),
                // No reply is coming, and `wait` answers in zero time from
                // here on -- treating this as a timeout tick burned a core
                // for the whole service deadline. The request dies now.
                Waited::Gone => {
                    self.fail_pending("the nom service transport closed before answering");
                }
            }
            self.dispatch();
        }
    }

    fn enqueue(&mut self, intent: Intent) {
        if intent.needs_settlement()
            && let Some(submission) = self.in_doubt.clone()
            && !self.settling()
        {
            self.queue.push_back(Intent::Settle(submission));
        }
        self.queue.push_back(intent);
    }

    /// Whether a settlement is already in flight or queued. One is enough: the
    /// queue is ordered, so a single settlement ahead of the queue precedes
    /// everything behind it.
    fn settling(&self) -> bool {
        matches!(
            self.pending.as_ref().map(|pending| &pending.intent),
            Some(Intent::Settle(_))
        ) || self
            .queue
            .iter()
            .any(|intent| matches!(intent, Intent::Settle(_)))
    }

    fn dispatch(&mut self) {
        if self.pending.is_some() {
            return;
        }
        let Some(intent) = self.queue.pop_front() else {
            return;
        };
        let call = intent.call();
        let label = call.describe();
        let was_driving = self.harness.drive_running();
        let ticket = self.harness.begin(call);
        // Any request at all restarts the refresh clock. Without this a request
        // that keeps failing becomes a request per frame against a service that
        // is not answering.
        self.last_refresh = Instant::now();
        self.pending = Some(Pending {
            intent,
            ticket,
            label,
            started: Instant::now(),
            was_driving,
        });
    }

    fn drain(&mut self) {
        while let Some((ticket, reply)) = self.harness.poll() {
            self.receive(ticket, reply);
        }
    }

    fn receive(&mut self, ticket: Ticket, reply: Reply) {
        // A ticket nothing is waiting for is the late answer to a request the
        // client already gave up on and reported. Acting on it now would
        // reverse a verdict the operator has already read.
        if self.pending.as_ref().map(|pending| pending.ticket) != Some(ticket) {
            return;
        }
        let Pending {
            intent,
            was_driving,
            ..
        } = self.pending.take().expect("ticket matched");
        match (intent, reply) {
            (Intent::Refresh, Reply::Snapshot(result)) => self.received_snapshot(result),
            (Intent::Settle(submission), Reply::InputStatus(result)) => {
                self.received_status(submission, result)
            }
            (
                Intent::Submit {
                    submission,
                    restore,
                },
                Reply::Submit(result),
            ) => self.received_submit(submission, restore, result),
            (Intent::Drive, Reply::Drive(result)) => match result {
                Ok(()) if was_driving => self.status = "driver was already running".to_owned(),
                Ok(()) => self.status = "driver running asynchronously".to_owned(),
                Err(RequestError::Refused(error)) => {
                    self.status = format!("driver refused to start: {error}")
                }
                // Retrying is safe, so the operator is told what is unknown
                // rather than being told it failed.
                Err(RequestError::Broken(error)) => {
                    self.status = format!("the driver may have started: {error}")
                }
            },
            (Intent::Recover, Reply::Recover(result)) => match result {
                Ok(()) => {
                    self.status = "recovery evidence recorded".to_owned();
                    self.queue.push_front(Intent::Refresh);
                    if self.auto_drive {
                        self.enqueue(Intent::Drive);
                    }
                }
                Err(RequestError::Refused(error)) => {
                    self.status = format!("recovery failed: {error}")
                }
                // Unlike `drive`, a retried `recover` after a lost reply
                // submits one more `(recover)` input at the new head. That is a
                // redundant durable event rather than a repeated operator
                // intent, so it is not retried on the operator's behalf; the
                // state is reported and the choice is theirs.
                Err(RequestError::Broken(error)) => {
                    self.status = format!("recovery may have been recorded: {error}")
                }
            },
            (Intent::Verify, Reply::Verify(result)) => {
                self.status = match result {
                    Ok(result) => result,
                    Err(error) => format!("store verification failed: {error}"),
                }
            }
            // The transport pairs every reply with the call that asked for it,
            // so this is a client bug rather than a backbone one. Say so: an
            // answer that may describe a durable write must not be discarded
            // in silence.
            (intent, reply) => {
                self.status = format!(
                    "internal error: {} was answered with {reply:?}",
                    intent.call().describe()
                );
            }
        }
    }

    /// Give up on a request that has outlived the deadline.
    ///
    /// The transport worker cannot time itself out while it is parked inside a
    /// read, so the deadline is enforced from here: end the service, and report
    /// the exchange as broken. Broken, not refused -- the backbone commits
    /// before it answers, so an abandoned submission may already be durable.
    fn check_deadline(&mut self) {
        let Some(pending) = self.pending.as_ref() else {
            return;
        };
        if pending.started.elapsed() < SERVICE_DEADLINE {
            return;
        }
        self.fail_pending(&format!(
            "nom service did not answer within {SERVICE_DEADLINE:?}"
        ));
    }

    /// End the pending request as broken, now. The abandon also covers the
    /// worker still being parked in a read that will never return.
    fn fail_pending(&mut self, reason: &str) {
        let Some(pending) = self.pending.as_ref() else {
            return;
        };
        let ticket = pending.ticket;
        let call = pending.intent.call();
        self.harness.abandon();
        self.receive(
            ticket,
            Reply::failed(&call, RequestError::Broken(reason.to_owned())),
        );
    }

    fn received_snapshot(&mut self, result: Result<Snapshot, RequestError>) {
        match result {
            Ok(snapshot) => {
                let old_head = self.snapshot.head;
                let follow_chat = self.snapshot.chat.is_empty()
                    || self.chat_selected + 1 == self.snapshot.chat.len();
                let follow_development = self.snapshot.development.is_empty()
                    || self.development_selected + 1 == self.snapshot.development.len();
                self.snapshot = snapshot;
                self.clamp_selections();
                self.reanchor_pending();
                if follow_chat {
                    self.chat_selected = self.snapshot.chat.len().saturating_sub(1);
                }
                if follow_development {
                    self.development_selected = self.snapshot.development.len().saturating_sub(1);
                }
                self.stale = false;
                self.last_refresh = Instant::now();
                if self.status.starts_with("opening") || self.snapshot.head != old_head {
                    self.status = format!("replayed head {}", self.snapshot.head);
                }
            }
            Err(error) => {
                // The snapshot is retained so the operator can still read what
                // was last true, but it is no longer a description of the
                // session -- and the decision keys act on identities from it.
                // Granting an approval that the backbone may have already
                // resolved is the failure this guards: the projection has to
                // stop being *authority* the moment it stops being current,
                // even though it is still worth showing.
                self.stale = true;
                self.status = format!("refresh failed: {error}");
            }
        }
    }

    /// Resolve a submission whose reply was lost.
    ///
    /// The input id is the idempotency key, so re-issuing the identical request
    /// under the identical id is safe: the store either applies it for the first
    /// time or reports it as a duplicate without moving the head.
    fn received_status(
        &mut self,
        submission: Submission,
        result: Result<InputStatus, RequestError>,
    ) {
        match result {
            Ok(InputStatus::Applied { .. }) => {
                self.in_doubt = None;
                self.status = format!("{} was applied after all", submission.describe());
                self.queue.push_front(Intent::Refresh);
            }
            Ok(InputStatus::Absent) => {
                self.queue.push_front(Intent::Submit {
                    submission,
                    restore: None,
                });
            }
            Err(error) => {
                self.status = format!(
                    "cannot settle whether {} was applied: {error}",
                    submission.describe()
                );
                // Everything queued behind the settlement was queued on the
                // assumption that it would resolve. Running any of it now is
                // exactly the second intent the settlement exists to prevent.
                self.discard_queue();
            }
        }
    }

    fn received_submit(
        &mut self,
        submission: Submission,
        restore: Option<Composer>,
        result: Result<Applied, RequestError>,
    ) {
        match result {
            Ok(applied) => {
                self.in_doubt = None;
                self.status = match applied {
                    Applied::Accepted => "command durably accepted".to_owned(),
                    Applied::Duplicate => {
                        format!("{} had already been applied", submission.describe())
                    }
                };
                self.queue.push_front(Intent::Refresh);
                if self.auto_drive {
                    self.enqueue(Intent::Drive);
                }
            }
            // The backbone answered. Nothing was applied, and there is nothing
            // to resolve.
            //
            // Discarding a refused prompt is the worst possible response to a
            // refusal: the operator loses exactly the input they would need to
            // correct and resend, and the longer the input the more it costs.
            Err(RequestError::Refused(error)) => {
                self.in_doubt = None;
                self.status = format!("command refused: {error}");
                if let Some(composer) = restore {
                    match self.composer.as_ref() {
                        // The operator started typing something else while the
                        // request was in flight. Their live text outranks the
                        // refused one; clobbering it would lose more than it
                        // returned.
                        Some(open) if !open.text.is_empty() => {
                            self.status =
                                format!("command refused: {error} (typed text not restored)");
                        }
                        _ => self.composer = Some(composer),
                    }
                }
            }
            // No answer arrived. The request may already be durable, so the one
            // thing the client must not do is forget which input id it used.
            Err(RequestError::Broken(error)) => {
                self.status = format!("{} may have been applied: {error}", submission.describe());
                self.in_doubt = Some(submission);
                self.discard_queue();
            }
        }
    }

    /// Drop everything queued, because it was queued on an assumption that no
    /// longer holds. Refusing quietly would leave the operator watching an
    /// action that is never going to happen.
    fn discard_queue(&mut self) {
        let dropped = self.queue.len();
        self.queue.clear();
        if dropped > 0 {
            self.status = format!("{} ({dropped} queued action(s) dropped)", self.status);
        }
    }

    pub fn handle_key(&mut self, key: KeyEvent) {
        // Raw mode disables ISIG, so Ctrl-C is delivered here as an ordinary
        // key rather than as SIGINT. Nothing matched it, so the one thing every
        // terminal user reaches for when a program stops responding did
        // nothing at all -- and this client blocks on the backbone, so "stops
        // responding" is a state it genuinely reaches. It quits from anywhere,
        // ahead of the help screen and the composer, because a key that is
        // conditional on which pane has focus is not an escape hatch.
        if key.code == KeyCode::Char('c') && key.modifiers.contains(KeyModifiers::CONTROL) {
            self.quit = true;
            return;
        }
        if self.show_help {
            self.show_help = false;
            return;
        }
        if self.composer.is_some() {
            self.handle_composer_key(key);
        } else {
            self.handle_normal_key(key);
        }
    }

    fn handle_composer_key(&mut self, key: KeyEvent) {
        match (key.code, key.modifiers) {
            (KeyCode::Esc, _) => {
                self.composer = None;
                self.status = "input cancelled".to_owned();
            }
            (KeyCode::Enter, KeyModifiers::NONE) => self.submit_composer(),
            (KeyCode::Char('j'), modifiers) if modifiers.contains(KeyModifiers::CONTROL) => {
                if let Some(composer) = self.composer.as_mut() {
                    composer.insert('\n');
                }
            }
            (KeyCode::Char('t'), modifiers) if modifiers.contains(KeyModifiers::CONTROL) => {
                if let Some(Composer {
                    kind: ComposeKind::Prompt(kind),
                    ..
                }) = self.composer.as_mut()
                {
                    *kind = kind.next();
                }
            }
            (KeyCode::Char(character), modifiers)
                if !modifiers.intersects(KeyModifiers::CONTROL | KeyModifiers::ALT) =>
            {
                if let Some(composer) = self.composer.as_mut() {
                    composer.insert(character);
                }
            }
            (KeyCode::Backspace, _) => {
                if let Some(composer) = self.composer.as_mut() {
                    composer.backspace();
                }
            }
            (KeyCode::Delete, _) => {
                if let Some(composer) = self.composer.as_mut() {
                    composer.delete();
                }
            }
            (KeyCode::Left, _) => {
                if let Some(composer) = self.composer.as_mut() {
                    composer.cursor = composer.cursor.saturating_sub(1);
                }
            }
            (KeyCode::Right, _) => {
                if let Some(composer) = self.composer.as_mut() {
                    composer.cursor = (composer.cursor + 1).min(composer.length());
                }
            }
            (KeyCode::Home, _) => {
                if let Some(composer) = self.composer.as_mut() {
                    composer.cursor = 0;
                }
            }
            (KeyCode::End, _) => {
                if let Some(composer) = self.composer.as_mut() {
                    composer.cursor = composer.length();
                }
            }
            _ => {}
        }
    }

    fn handle_normal_key(&mut self, key: KeyEvent) {
        match (key.code, key.modifiers) {
            (KeyCode::Char('q'), _) => self.quit = true,
            (KeyCode::Char('?'), _) => self.show_help = true,
            (KeyCode::Tab, _) => {
                self.focus = match self.focus {
                    Focus::Chat => Focus::Development,
                    Focus::Development => Focus::Chat,
                }
            }
            (KeyCode::Left, _) => self.focus = Focus::Chat,
            (KeyCode::Right, _) => self.focus = Focus::Development,
            (KeyCode::Up | KeyCode::Char('k'), _) => self.move_selected(-1),
            (KeyCode::Down | KeyCode::Char('j'), _) => self.move_selected(1),
            (KeyCode::PageUp, _) => self.move_selected(-10),
            (KeyCode::PageDown, _) => self.move_selected(10),
            (KeyCode::Home, _) => self.select_edge(false),
            (KeyCode::End, _) => self.select_edge(true),
            (KeyCode::Char('i') | KeyCode::Char('p'), _) => {
                self.composer = Some(Composer::new(ComposeKind::Prompt(WorkKind::Coding)));
            }
            (KeyCode::Char('s'), _) => {
                self.composer = Some(Composer::new(ComposeKind::Steer));
            }
            (KeyCode::Char('r'), modifiers) if modifiers.contains(KeyModifiers::CONTROL) => {
                self.recover()
            }
            (KeyCode::Char('r'), _) => self.begin_reaction(),
            (KeyCode::Char('-'), _) => self.remove_reaction(),
            (KeyCode::Char('g'), _) => self.grant_selected(),
            (KeyCode::Char('n'), _) => self.begin_deny(),
            (KeyCode::Char('a'), _) => self.begin_answer(),
            (KeyCode::Char('x'), _) => {
                // The scope is the client's own pick of the first parentless
                // one, which `send` and `steer` never have to make -- there the
                // backbone supplies it. With more than one parentless scope the
                // pick is arbitrary, and cancelling an arbitrary scope is worse
                // than not cancelling: refuse and say why rather than act on a
                // guess the help text presents as certain.
                if self.snapshot.root_scope_ambiguous {
                    self.status =
                        "cannot cancel: the session has more than one root scope".to_owned();
                } else if self.snapshot.root_scope.is_empty() {
                    self.status = "cannot cancel: no root scope in the snapshot".to_owned();
                } else {
                    self.composer = Some(Composer::new(ComposeKind::Cancel {
                        scope: self.snapshot.root_scope.clone(),
                    }));
                }
            }
            (KeyCode::Char('d'), _) => self.request_drive(),
            (KeyCode::Char('v'), _) => self.verify(),
            (KeyCode::Char('u'), _) => self.request_refresh(),
            (KeyCode::Char('['), _) => self.move_pending(-1),
            (KeyCode::Char(']'), _) => self.move_pending(1),
            _ => {}
        }
    }

    fn move_selected(&mut self, amount: isize) {
        let (selected, length) = match self.focus {
            Focus::Chat => (&mut self.chat_selected, self.snapshot.chat.len()),
            Focus::Development => (
                &mut self.development_selected,
                self.snapshot.development.len(),
            ),
        };
        if length == 0 {
            *selected = 0;
        } else {
            *selected = (*selected as isize + amount).clamp(0, length as isize - 1) as usize;
        }
    }

    fn select_edge(&mut self, end: bool) {
        match self.focus {
            Focus::Chat => {
                self.chat_selected = if end {
                    self.snapshot.chat.len().saturating_sub(1)
                } else {
                    0
                }
            }
            Focus::Development => {
                self.development_selected = if end {
                    self.snapshot.development.len().saturating_sub(1)
                } else {
                    0
                }
            }
        }
    }

    fn move_pending(&mut self, amount: isize) {
        let length = self.snapshot.pending.len();
        if length == 0 {
            self.pending_selected = 0;
        } else {
            self.pending_selected =
                (self.pending_selected as isize + amount).rem_euclid(length as isize) as usize;
        }
        self.anchor_pending();
    }

    /// Record the identity of the selected pending item so later refreshes can
    /// follow it.
    fn anchor_pending(&mut self) {
        self.pending_anchor = self
            .snapshot
            .pending
            .get(self.pending_selected)
            .map(|item| item.id.clone());
    }

    /// Move the index to wherever the anchored item now lives. If it is gone,
    /// drop the anchor and fall back to the first item; the rendered-frame
    /// guard then refuses any decision until the user has seen the new one.
    fn reanchor_pending(&mut self) {
        match &self.pending_anchor {
            Some(anchor) => {
                match self
                    .snapshot
                    .pending
                    .iter()
                    .position(|item| &item.id == anchor)
                {
                    Some(index) => self.pending_selected = index,
                    None => {
                        self.pending_anchor = None;
                        self.pending_selected = 0;
                    }
                }
            }
            None => self.anchor_pending(),
        }
    }

    /// Whether a decision key may act on `id`.
    ///
    /// Two conditions, for the same underlying reason. The item must be the one
    /// painted in the last frame, so a refresh landing between the frame the
    /// operator read and the key they pressed cannot redirect the decision onto
    /// something they never saw. And the projection must not be stale, because
    /// a projection the backbone has stopped confirming is a record of what was
    /// once true rather than a description of what is -- the approval may
    /// already have been resolved, and granting it again is a decision made on
    /// evidence that expired.
    fn decision_is_visible(&self, id: &str) -> bool {
        !self.stale && self.rendered_pending.as_deref() == Some(id)
    }

    /// The reason a decision on `id` was declined, for the status line.
    fn decision_refusal(&self, id: &str) -> String {
        if self.stale {
            "the projection is stale; press u to refresh before deciding".to_owned()
        } else {
            format!("pending decision changed to {id}; look again")
        }
    }

    fn begin_reaction(&mut self) {
        let Some(message) = self.snapshot.chat.get(self.chat_selected) else {
            self.status = "there is no selected message".to_owned();
            return;
        };
        self.composer = Some(Composer::new(ComposeKind::React {
            message_id: message.id.clone(),
        }));
    }

    fn remove_reaction(&mut self) {
        let reaction = self
            .snapshot
            .chat
            .get(self.chat_selected)
            .and_then(|message| {
                message
                    .reactions
                    .iter()
                    .rev()
                    .find(|reaction| reaction.active)
            })
            .cloned();
        let Some(reaction) = reaction else {
            self.status = "selected message has no active reaction".to_owned();
            return;
        };
        let input = self.next_id("input:unreact");
        self.submit(Submission::Unreact {
            input,
            reaction: reaction.id,
        });
    }

    fn grant_selected(&mut self) {
        let Some(item) = self.snapshot.pending.get(self.pending_selected).cloned() else {
            self.status = "there is no pending decision".to_owned();
            return;
        };
        let PendingKind::Approval { execution_digest } = item.kind else {
            self.status = "selected pending item is not an approval".to_owned();
            return;
        };
        if execution_digest.is_empty() {
            self.status = "approval has no execution digest; refusing".to_owned();
            return;
        }
        if !self.decision_is_visible(&item.id) {
            self.status = self.decision_refusal(&item.id);
            return;
        }
        let input = self.next_id("input:grant");
        self.submit(Submission::Grant {
            input,
            approval: item.id,
            digest: execution_digest,
        });
    }

    fn begin_deny(&mut self) {
        let Some(item) = self.snapshot.pending.get(self.pending_selected) else {
            self.status = "there is no pending decision".to_owned();
            return;
        };
        if !matches!(item.kind, PendingKind::Approval { .. }) {
            self.status = "selected pending item is not an approval".to_owned();
            return;
        }
        let approval_id = item.id.clone();
        if !self.decision_is_visible(&approval_id) {
            self.status = self.decision_refusal(&approval_id);
            return;
        }
        self.composer = Some(Composer::new(ComposeKind::Deny { approval_id }));
    }

    fn begin_answer(&mut self) {
        let Some(item) = self.snapshot.pending.get(self.pending_selected) else {
            self.status = "there is no pending question".to_owned();
            return;
        };
        let PendingKind::Question { await_id } = &item.kind else {
            self.status = "selected pending item is not a question".to_owned();
            return;
        };
        let question_id = item.id.clone();
        let await_id = await_id.clone();
        if !self.decision_is_visible(&question_id) {
            self.status = format!("pending decision changed to {question_id}; look again");
            return;
        }
        self.composer = Some(Composer::new(ComposeKind::Answer {
            question_id,
            await_id,
        }));
    }

    fn submit_composer(&mut self) {
        let Some(composer) = self.composer.take() else {
            return;
        };
        // The composer is kept so a refusal can hand the typed text back.
        let typed = composer.clone();
        let text = composer.text.trim().to_owned();
        if text.is_empty() {
            self.status = "empty input was not submitted".to_owned();
            return;
        }
        match composer.kind {
            ComposeKind::Prompt(kind) => {
                let input = self.next_id("input:send");
                self.submit_typed_kind(
                    typed.clone(),
                    Submission::Send {
                        input,
                        text,
                        kind: kind.as_str().to_owned(),
                    },
                );
            }
            ComposeKind::Steer => {
                let input = self.next_id("input:steer");
                self.submit_typed_kind(typed.clone(), Submission::Steer { input, text });
            }
            ComposeKind::React { message_id } => {
                let input = self.next_id("input:react");
                let reaction = self.next_id("reaction");
                self.submit_typed_kind(
                    typed.clone(),
                    Submission::React {
                        input,
                        reaction,
                        message: message_id,
                        emoji: text,
                    },
                );
            }
            ComposeKind::Deny { approval_id } => {
                let input = self.next_id("input:deny");
                self.submit_typed_kind(
                    typed.clone(),
                    Submission::Deny {
                        input,
                        approval: approval_id,
                        reason: text,
                    },
                );
            }
            ComposeKind::Answer {
                question_id,
                await_id,
            } => {
                let input = self.next_id("input:respond");
                self.submit_typed_kind(
                    typed.clone(),
                    Submission::Respond {
                        input,
                        await_id,
                        question: question_id,
                        text,
                    },
                );
            }
            ComposeKind::Cancel { scope } => {
                let input = self.next_id("input:cancel");
                self.submit_typed_kind(
                    typed.clone(),
                    Submission::Cancel {
                        input,
                        scope,
                        reason: text,
                    },
                );
            }
        }
    }

    /// Queue a mutating request. Any submission whose outcome is still unknown
    /// is settled first, because submitting a second intent while the first is
    /// in doubt is how a lost reply becomes two durable inputs.
    fn submit(&mut self, submission: Submission) {
        self.enqueue(Intent::Submit {
            submission,
            restore: None,
        });
        self.status = "queued".to_owned();
    }

    /// Queue text the operator typed, keeping the composer so a refusal can
    /// hand it back.
    ///
    /// A broken exchange deliberately does *not* restore it, because that
    /// submission is in doubt and may already be durable -- retyping it would
    /// be a second intent, which is the defect TUI-10 repaired.
    fn submit_typed_kind(&mut self, composer: Composer, submission: Submission) {
        self.enqueue(Intent::Submit {
            submission,
            restore: Some(composer),
        });
        self.status = "queued".to_owned();
    }

    /// `drive` carries no input id, so it settles an outstanding submission
    /// first rather than driving a session whose latest input may or may not be
    /// in it. `Intent::needs_settlement` is what arranges that.
    pub fn request_drive(&mut self) {
        self.enqueue(Intent::Drive);
    }

    fn recover(&mut self) {
        self.enqueue(Intent::Recover);
    }

    fn verify(&mut self) {
        self.enqueue(Intent::Verify);
    }

    fn next_id(&mut self, prefix: &str) -> String {
        self.ids = self.ids.wrapping_add(1);
        let epoch = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_micros();
        format!("{prefix}:tui:{epoch}:{}", self.ids)
    }

    fn clamp_selections(&mut self) {
        self.chat_selected = self
            .chat_selected
            .min(self.snapshot.chat.len().saturating_sub(1));
        self.development_selected = self
            .development_selected
            .min(self.snapshot.development.len().saturating_sub(1));
        self.pending_selected = self
            .pending_selected
            .min(self.snapshot.pending.len().saturating_sub(1));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{PendingItem, PendingKind};
    use std::path::PathBuf;

    /// The busy-spin: a dead transport answers `wait` in zero time, and
    /// settle used to read that as a timeout tick and burn a core for the
    /// whole 120 s service deadline doing nothing. A dead transport ends the
    /// pending request now, and the snapshot is honestly stale.
    #[test]
    fn settle_ends_promptly_when_the_transport_is_gone() {
        let harness = Harness::new(
            PathBuf::from("unused-nom"),
            PathBuf::from("unused.sqlite3"),
            "session:test".to_owned(),
        );
        let _calls = harness.install_severed_transport();
        let mut app = App::new(harness, false);
        app.enqueue(Intent::Refresh);
        let started = Instant::now();
        app.settle();
        assert!(app.pending.is_none(), "the pending request must be resolved");
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "settle must not spin out the service deadline on a dead transport"
        );
        assert!(app.stale, "a refresh that cannot happen leaves the view stale");
    }

    #[test]
    fn composer_edits_unicode_by_character() {
        let mut composer = Composer::new(ComposeKind::Steer);
        composer.insert('a');
        composer.insert('🧬');
        composer.insert('b');
        composer.cursor = 2;
        composer.backspace();
        assert_eq!(composer.text, "ab");
        assert_eq!(composer.cursor, 1);
        composer.delete();
        assert_eq!(composer.text, "a");
    }

    #[test]
    fn backspace_removes_a_whole_combining_sequence() {
        let mut composer = Composer::new(ComposeKind::Steer);
        for character in "e\u{301}".chars() {
            composer.insert(character);
        }
        assert_eq!(composer.text, "e\u{301}");
        // One backspace must remove é as a unit: deleting only the combining
        // mark would leave a bare "e" the operator never typed.
        composer.backspace();
        assert_eq!(composer.text, "");
        assert_eq!(composer.cursor, 0);
    }

    #[test]
    fn cursor_and_delete_move_by_grapheme() {
        let mut composer = Composer::new(ComposeKind::Steer);
        for character in "a\u{1F1FA}\u{1F1F8}b".chars() {
            composer.insert(character);
        }
        // Two graphemes follow "a": the flag (one grapheme, two chars) and b.
        assert_eq!(composer.cursor, 3);
        composer.cursor = 1;
        composer.delete();
        assert_eq!(composer.text, "ab");
        assert_eq!(composer.cursor, 1);
    }

    #[test]
    fn driving_state_distinguishes_assumed_from_confirmed() {
        // No snapshot has landed, so there is no backbone answer at all.
        let app = offline_app();
        assert!(!app.harness.drive_running());
        assert!(!app.harness.drive_confirmed());
    }

    fn offline_app() -> App {
        // Never dispatches: every assertion below exercises a path that
        // returns before a request is built, so no service is ever spawned.
        App::new(
            Harness::new(
                PathBuf::from("/nonexistent/nom"),
                PathBuf::from("/nonexistent/nom.sqlite3"),
                "session:test".to_owned(),
            ),
            false,
        )
    }

    fn approval(id: &str) -> PendingItem {
        PendingItem {
            id: id.to_owned(),
            kind: PendingKind::Approval {
                execution_digest: "digest".to_owned(),
            },
            summary: "waiting".to_owned(),
            detail: Vec::new(),
        }
    }

    #[test]
    fn a_decision_requires_the_item_that_was_rendered() {
        let mut app = offline_app();
        app.snapshot.pending = vec![approval("approval:a")];
        // The frame the user read showed approval:a.
        app.rendered_pending = Some("approval:a".to_owned());

        // A refresh replaces the list before the keypress is handled.
        app.snapshot.pending = vec![approval("approval:b")];
        app.grant_selected();
        assert!(
            app.status.contains("approval:b") && app.status.contains("look again"),
            "grant must refuse an item that was never rendered, got {:?}",
            app.status
        );

        // Deny and answer are guarded the same way, and neither opens a
        // composer bound to the unseen item.
        app.begin_deny();
        assert!(app.composer.is_none());
        app.snapshot.pending = vec![PendingItem {
            id: "question:b".to_owned(),
            kind: PendingKind::Question {
                await_id: "await:b".to_owned(),
            },
            summary: "waiting".to_owned(),
            detail: Vec::new(),
        }];
        app.begin_answer();
        assert!(app.composer.is_none());
    }

    #[test]
    fn pending_selection_follows_its_item_across_a_reorder() {
        let mut app = offline_app();
        app.snapshot.pending = vec![approval("approval:a"), approval("approval:b")];
        app.move_pending(1);
        assert_eq!(app.pending_selected, 1);
        assert_eq!(app.pending_anchor.as_deref(), Some("approval:b"));

        // approval:a is decided elsewhere and leaves the list. The index must
        // follow approval:b rather than stay at a position now holding
        // something else.
        app.snapshot.pending = vec![approval("approval:c"), approval("approval:b")];
        app.reanchor_pending();
        assert_eq!(app.pending_selected, 1);
        assert_eq!(
            app.snapshot.pending[app.pending_selected].id,
            "approval:b".to_owned()
        );

        // When the anchored item is gone the anchor is dropped, and the
        // rendered-frame guard keeps the fallback from being actionable.
        app.snapshot.pending = vec![approval("approval:c")];
        app.reanchor_pending();
        assert_eq!(app.pending_anchor, None);
        assert_eq!(app.pending_selected, 0);
        app.rendered_pending = None;
        app.grant_selected();
        assert!(app.status.contains("look again"), "{:?}", app.status);
    }

    #[test]
    fn work_kind_cycle_is_total() {
        assert_eq!(WorkKind::Coding.next(), WorkKind::Research);
        assert_eq!(WorkKind::Research.next(), WorkKind::Verification);
        assert_eq!(WorkKind::Verification.next(), WorkKind::Coding);
    }
}
