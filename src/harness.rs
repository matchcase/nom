use std::collections::VecDeque;
use std::ffi::{OsStr, OsString};
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use lexpr::Value;

use crate::canonical::to_canonical;
use crate::model::{Snapshot, parse_snapshot_value};

/// The protocol's own bound, in bytes, matching `canonical-byte-limit` in
/// `scheme/nom/base.sls`.
///
/// This used to be 64 MiB against the backbone's 1 MiB, and the disagreement is
/// not a harmless margin: the client would accumulate up to 64 MiB in memory
/// for a line the backbone could never legally have produced, so a service that
/// went wrong found the client willing to follow it there. Reading the same
/// bound the backbone writes means the client stops at the first byte that
/// cannot be part of a legal reply.
const SERVICE_LINE_MAXIMUM: usize = 1024 * 1024;
const SERVICE_DIAGNOSTIC_MAXIMUM: usize = 8 * 1024;

/// Why a request did not succeed. The distinction is not cosmetic: a refusal
/// is the backbone's own answer and says the input was not applied, while a
/// broken exchange leaves the outcome unknown, because the request may have
/// been applied and committed before the reply was lost. Reporting the second
/// as though it were the first is what makes a client mint a fresh
/// idempotency key and apply one intent twice.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RequestError {
    Refused(String),
    Broken(String),
}

impl RequestError {
    pub fn message(&self) -> &str {
        match self {
            RequestError::Refused(message) | RequestError::Broken(message) => message,
        }
    }
}

impl From<RequestError> for String {
    fn from(error: RequestError) -> Self {
        error.message().to_owned()
    }
}

impl std::fmt::Display for RequestError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(self.message())
    }
}

/// What became of an input id the client already submitted.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum InputStatus {
    Applied { result: String },
    Absent,
}

/// How the backbone disposed of a submission it answered.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Applied {
    /// Applied now.
    Accepted,
    /// This input id already carried this exact content, so the earlier
    /// application stands and nothing was added.
    Duplicate,
}

/// The submission status inside a service reply.
///
/// The wire says `ok` for every submission the service managed to answer,
/// including the ones the backbone refused, so the transport's verdict is not
/// the backbone's. `submission-datum` and `client-send!` project the status at
/// different positions, and both are handled here rather than at each caller.
fn submission_status(response: &Value) -> Option<&str> {
    let fields = response.to_ref_vec()?;
    match fields.first()?.as_symbol()? {
        "submission" if fields.len() == 4 => fields[1].as_symbol(),
        "client-send" if fields.len() == 6 => fields[4].as_symbol(),
        _ => None,
    }
}

struct Service {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
    diagnostics: Arc<Mutex<String>>,
    /// Set by the stderr reader when it reaches end of pipe, so a failure path
    /// can tell "nothing was written" from "not read yet".
    drained: Arc<AtomicBool>,
    next_request: u64,
}

impl Service {
    /// `shared` receives the pid the moment the child exists, before the
    /// greeting is read. Publishing it later left a window -- the whole of the
    /// backbone's startup -- in which a service that never greets could not be
    /// abandoned by anyone, and a client waiting on it had nothing to kill.
    fn spawn(cli: &Path, database: &Path, session: &str, shared: &Shared) -> Result<Self, String> {
        let mut child = Command::new(cli)
            .arg("serve")
            .arg(database)
            .arg(session)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|error| format!("could not start {}: {error}", cli.display()))?;
        *lock(&shared.pid) = Some(child.id());
        // The client may have decided to quit between the loop's check and
        // this line. It reads the pid only after setting the flag, so one of
        // the two sees the other: either it finds a pid to kill, or this finds
        // the flag and kills the child itself.
        if shared.stopping.load(Ordering::Acquire) {
            *lock(&shared.pid) = None;
            let _ = child.kill();
            let _ = child.wait();
            return Err("the client is shutting down".to_owned());
        }
        let pipes = child.stdin.take().zip(child.stdout.take());
        let Some((input, stdout)) = pipes else {
            *lock(&shared.pid) = None;
            let _ = child.kill();
            let _ = child.wait();
            return Err("nom service has no pipes".to_owned());
        };
        // The service reports why it is dying on stderr. Discarding it left
        // every transport failure indistinguishable from every other, so drain
        // it into a bounded buffer that the error path can quote. The drain
        // also keeps the pipe from filling and blocking the child.
        let diagnostics = Arc::new(Mutex::new(String::new()));
        let drained = Arc::new(AtomicBool::new(false));
        if let Some(mut stderr) = child.stderr.take() {
            let sink = Arc::clone(&diagnostics);
            let drained = Arc::clone(&drained);
            std::thread::spawn(move || {
                let mut buffer = [0u8; 4096];
                while let Ok(count) = stderr.read(&mut buffer) {
                    if count == 0 {
                        break;
                    }
                    let Ok(mut sink) = sink.lock() else { break };
                    sink.push_str(&String::from_utf8_lossy(&buffer[..count]));
                    if sink.len() > SERVICE_DIAGNOSTIC_MAXIMUM {
                        let keep = sink.len() - SERVICE_DIAGNOSTIC_MAXIMUM;
                        let keep = (keep..sink.len())
                            .find(|index| sink.is_char_boundary(*index))
                            .unwrap_or(sink.len());
                        sink.replace_range(..keep, "");
                    }
                }
                drained.store(true, Ordering::Release);
            });
        } else {
            drained.store(true, Ordering::Release);
        }
        let mut output = BufReader::new(stdout);
        let greeting = greet(&mut output, &mut child, session, shared);
        if let Err(error) = greeting {
            // The child is published and possibly still running. Unpublish
            // before reaping, never after, so no one can read a pid whose
            // process has already been waited for and reassigned.
            *lock(&shared.pid) = None;
            let _ = child.kill();
            let _ = child.wait();
            return Err(error);
        }
        Ok(Self {
            child,
            input,
            output,
            diagnostics,
            drained,
            next_request: 0,
        })
    }

    /// The tail of what the service wrote to stderr, if anything.
    ///
    /// A dying service closes stdout and writes its reason to stderr at very
    /// nearly the same moment, and the two travel on different threads. Reading
    /// the buffer the instant stdout ends therefore usually finds it empty, and
    /// the error quotes nothing -- which is the whole point of keeping it. So
    /// wait, briefly and with a bound, for the drain to reach end of pipe.
    /// Only failure paths call this, so the wait is never on the fast path.
    fn diagnostic(&self) -> Option<String> {
        let deadline = Instant::now() + DIAGNOSTIC_SETTLE;
        while !self.drained.load(Ordering::Acquire) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(5));
        }
        let text = self.diagnostics.lock().ok()?;
        let trimmed = text.trim();
        if trimmed.is_empty() {
            None
        } else {
            Some(trimmed.to_owned())
        }
    }

    fn broken(&self, message: String) -> RequestError {
        match self.diagnostic() {
            Some(diagnostic) => {
                RequestError::Broken(format!("{message}; service said: {diagnostic}"))
            }
            None => RequestError::Broken(message),
        }
    }

    fn request(
        &mut self,
        command: &str,
        arguments: Vec<Value>,
        shared: &Shared,
    ) -> Result<Value, RequestError> {
        self.next_request = self.next_request.wrapping_add(1);
        let request_id = format!("tui-request:{}", self.next_request);
        let request = Value::list(
            [
                Value::symbol("request"),
                Value::from(request_id.clone()),
                Value::symbol(command),
            ]
            .into_iter()
            .chain(arguments),
        );
        // Encoding fails before anything is written, so the request provably
        // did not reach the backbone.
        let request = to_canonical(&request).map_err(|error| {
            RequestError::Refused(format!("could not encode service request: {error}"))
        })?;
        // Nothing bounded the write side at all. A request the backbone must
        // reject as oversized is better refused here, where the outcome is
        // known -- once the bytes are on the pipe the request may have been
        // applied, and the client would have to treat a certain rejection as
        // an unknown.
        if request.len() > SERVICE_LINE_MAXIMUM {
            return Err(RequestError::Refused(format!(
                "request of {} bytes exceeds the {SERVICE_LINE_MAXIMUM} byte protocol bound",
                request.len()
            )));
        }
        // Everything from here on may have been applied. A partial write can
        // still deliver a complete earlier request, and the backbone commits
        // before it answers, so none of these failures may be reported as a
        // refusal.
        self.input
            .write_all(request.as_bytes())
            .and_then(|_| self.input.write_all(b"\n"))
            .and_then(|_| self.input.flush())
            .map_err(|error| self.broken(format!("could not write to nom service: {error}")))?;

        let response = read_service_line(&mut self.output, &mut self.child, shared)
            .map_err(|error| self.broken(error))?;
        let response = response
            .to_vec()
            .ok_or_else(|| self.broken(format!("invalid nom service response: {response}")))?;
        if response.len() != 4
            || response[0].as_symbol() != Some("response")
            || response[1].as_str() != Some(&request_id)
        {
            return Err(self.broken(format!("mismatched nom service response: {response:?}")));
        }
        match response[2].as_symbol() {
            Some("ok") => Ok(response[3].clone()),
            // The backbone answered, under this request id, that it refused.
            // `service-respond` wraps the whole dispatch, so nothing was
            // committed.
            Some("error") => Err(RequestError::Refused(
                response[3]
                    .as_str()
                    .map(str::to_owned)
                    .unwrap_or_else(|| response[3].to_string()),
            )),
            _ => Err(self.broken(format!(
                "invalid nom service response status: {}",
                response[2]
            ))),
        }
    }

    fn shutdown(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// How long a single reply may take before the client gives up on it.
///
/// The backbone dequeues between drive batches, so a live provider call can
/// hold a reply for as long as that call takes. Without a deadline the caller
/// waits there indefinitely, with no way to tell a slow answer from a dead one.
/// The bound is generous because exceeding it retires the service, and a
/// provider call that legitimately takes a minute must not be mistaken for a
/// hang.
///
/// The deadline below is not enough on its own. It is checked between reads,
/// and a service that has gone silent without closing its pipe leaves the
/// reader parked inside `fill_buf` where the check never runs again. Only a
/// second thread can end that wait, which is what `Harness::abandon` is for:
/// the waiting caller kills the service process, the read returns, and the
/// exchange is reported broken. The in-loop check remains as the cheap case,
/// for a service that dribbles bytes without ever finishing a line.
pub const SERVICE_DEADLINE: Duration = Duration::from_secs(120);

/// How long a failure path may wait for the service's own account of itself --
/// its stderr drain to reach end of pipe, or its exit status to be reapable.
/// Both follow the closing of stdout by microseconds; the bound is generous
/// only so that a loaded machine still gets the real message.
const DIAGNOSTIC_SETTLE: Duration = Duration::from_millis(500);

/// Read and check the service's opening line. Split out so that every way it
/// can fail leaves through one error path in `spawn`, which is what makes
/// "unpublish before reaping" enforceable rather than repeated four times.
fn greet(
    output: &mut BufReader<ChildStdout>,
    child: &mut Child,
    session: &str,
    shared: &Shared,
) -> Result<(), String> {
    let ready = read_service_line(output, child, shared)?;
    let ready = ready
        .to_ref_vec()
        .ok_or_else(|| format!("invalid nom service greeting: {ready}"))?;
    if ready.first().and_then(|value| value.as_symbol()) == Some("error") {
        return Err(ready
            .get(1)
            .and_then(|value| value.as_str())
            .map(str::to_owned)
            .unwrap_or_else(|| format!("nom service refused startup: {ready:?}")));
    }
    if ready.len() != 3
        || ready[0].as_symbol() != Some("nom-service")
        || ready[1].as_i64() != Some(1)
        || ready[2].as_str() != Some(session)
    {
        return Err(format!("unsupported nom service greeting: {ready:?}"));
    }
    Ok(())
}

fn read_service_line(
    output: &mut BufReader<ChildStdout>,
    child: &mut Child,
    shared: &Shared,
) -> Result<Value, String> {
    let deadline = Instant::now() + SERVICE_DEADLINE;
    let mut bytes = Vec::new();
    loop {
        if Instant::now() >= deadline {
            *lock(&shared.pid) = None;
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!(
                "nom service did not answer within {SERVICE_DEADLINE:?}"
            ));
        }
        let available = output
            .fill_buf()
            .map_err(|error| format!("could not read nom service: {error}"))?;
        if available.is_empty() {
            break;
        }
        let end = available
            .iter()
            .position(|byte| *byte == b'\n')
            .map(|position| position + 1)
            .unwrap_or(available.len());
        if bytes.len() + end > SERVICE_LINE_MAXIMUM {
            *lock(&shared.pid) = None;
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!(
                "nom service response exceeds {SERVICE_LINE_MAXIMUM} bytes"
            ));
        }
        bytes.extend_from_slice(&available[..end]);
        output.consume(end);
        if bytes.last() == Some(&b'\n') {
            break;
        }
    }
    if bytes.is_empty() {
        // End of pipe means the service is on its way out, but `try_wait` right
        // here usually beats the kernel to the exit status and reports the
        // process as still live -- so the error said "closed its output" for
        // what was plainly an exit. Give the reap a bounded chance to land.
        // `try_wait` reaps, so the pid must stop being published first.
        *lock(&shared.pid) = None;
        let settle = Instant::now() + DIAGNOSTIC_SETTLE;
        let status = loop {
            let status = child
                .try_wait()
                .map_err(|error| format!("could not inspect nom service: {error}"))?;
            if status.is_some() || Instant::now() >= settle {
                break status;
            }
            std::thread::sleep(Duration::from_millis(5));
        };
        return Err(match status {
            Some(status) => format!("nom service exited with {status}"),
            None => "nom service closed its output".to_owned(),
        });
    }
    let line =
        String::from_utf8(bytes).map_err(|_| "nom service returned non-UTF-8 output".to_owned())?;
    lexpr::from_str(line.trim())
        .map_err(|error| format!("nom service returned noncanonical output: {error}"))
}

/// A mutating request together with the input id that identifies it. The id is
/// the backbone's idempotency key: `store-submit!` applies an id at most once
/// and reports a content-identical resubmission as a duplicate. Keeping the id
/// with the request is what makes a retry a retry rather than a second intent.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Submission {
    Send {
        input: String,
        text: String,
        kind: String,
    },
    Steer {
        input: String,
        text: String,
    },
    React {
        input: String,
        reaction: String,
        message: String,
        emoji: String,
    },
    Unreact {
        input: String,
        reaction: String,
    },
    Grant {
        input: String,
        approval: String,
        digest: String,
    },
    Deny {
        input: String,
        approval: String,
        reason: String,
    },
    Respond {
        input: String,
        await_id: String,
        question: String,
        text: String,
    },
    Cancel {
        input: String,
        scope: String,
        reason: String,
    },
}

impl Submission {
    pub fn input(&self) -> &str {
        match self {
            Submission::Send { input, .. }
            | Submission::Steer { input, .. }
            | Submission::React { input, .. }
            | Submission::Unreact { input, .. }
            | Submission::Grant { input, .. }
            | Submission::Deny { input, .. }
            | Submission::Respond { input, .. }
            | Submission::Cancel { input, .. } => input,
        }
    }

    pub fn describe(&self) -> &'static str {
        match self {
            Submission::Send { .. } => "send",
            Submission::Steer { .. } => "steer",
            Submission::React { .. } => "react",
            Submission::Unreact { .. } => "unreact",
            Submission::Grant { .. } => "grant",
            Submission::Deny { .. } => "deny",
            Submission::Respond { .. } => "respond",
            Submission::Cancel { .. } => "cancel",
        }
    }

    fn wire(&self) -> (&'static str, Vec<Value>) {
        match self {
            Submission::Send { input, text, kind } => (
                "send",
                vec![
                    Value::from(input.as_str()),
                    Value::from(text.as_str()),
                    Value::symbol(kind.as_str()),
                ],
            ),
            Submission::Steer { input, text } => (
                "steer",
                vec![Value::from(input.as_str()), Value::from(text.as_str())],
            ),
            Submission::React {
                input,
                reaction,
                message,
                emoji,
            } => (
                "react",
                vec![
                    Value::from(input.as_str()),
                    Value::from(reaction.as_str()),
                    Value::from(message.as_str()),
                    Value::from(emoji.as_str()),
                ],
            ),
            Submission::Unreact { input, reaction } => (
                "unreact",
                vec![Value::from(input.as_str()), Value::from(reaction.as_str())],
            ),
            Submission::Grant {
                input,
                approval,
                digest,
            } => (
                "grant",
                vec![
                    Value::from(input.as_str()),
                    Value::from(approval.as_str()),
                    Value::from(digest.as_str()),
                ],
            ),
            Submission::Deny {
                input,
                approval,
                reason,
            } => (
                "deny",
                vec![
                    Value::from(input.as_str()),
                    Value::from(approval.as_str()),
                    Value::from(reason.as_str()),
                ],
            ),
            Submission::Respond {
                input,
                await_id,
                question,
                text,
            } => (
                "respond",
                vec![
                    Value::from(input.as_str()),
                    Value::from(await_id.as_str()),
                    Value::from(question.as_str()),
                    Value::from(text.as_str()),
                ],
            ),
            Submission::Cancel {
                input,
                scope,
                reason,
            } => (
                "cancel",
                vec![
                    Value::from(input.as_str()),
                    Value::from(scope.as_str()),
                    Value::from(reason.as_str()),
                ],
            ),
        }
    }
}

/// One request the client makes of the backbone.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Call {
    Snapshot,
    Submit(Submission),
    InputStatus(String),
    Drive,
    Recover,
    Verify,
}

impl Call {
    fn wire(&self) -> (&'static str, Vec<Value>) {
        match self {
            Call::Snapshot => ("snapshot", Vec::new()),
            Call::Submit(submission) => submission.wire(),
            Call::InputStatus(input) => ("input-status", vec![Value::from(input.as_str())]),
            Call::Drive => ("drive", Vec::new()),
            Call::Recover => ("recover", Vec::new()),
            Call::Verify => ("verify-store", Vec::new()),
        }
    }

    /// What to call this while it is in flight, in a sentence the operator
    /// reads rather than a command name.
    pub fn describe(&self) -> &'static str {
        match self {
            Call::Snapshot => "refreshing",
            Call::Submit(submission) => submission.describe(),
            Call::InputStatus(_) => "settling an unresolved input",
            Call::Drive => "starting the driver",
            Call::Recover => "recording recovery",
            Call::Verify => "verifying the store",
        }
    }
}

/// The backbone's answer to a `Call`, parsed.
///
/// Each variant pairs with the `Call` variant of the same name. The transport
/// preserves that pairing, so a caller that receives a reply of the wrong shape
/// has a bug rather than a transport failure, and should say so rather than
/// quietly discard an answer that may describe a durable write.
#[derive(Debug)]
pub enum Reply {
    Snapshot(Result<Snapshot, RequestError>),
    Submit(Result<Applied, RequestError>),
    InputStatus(Result<InputStatus, RequestError>),
    Drive(Result<(), RequestError>),
    Recover(Result<(), RequestError>),
    Verify(Result<String, RequestError>),
}

impl Reply {
    /// The reply a `Call` gets when the exchange failed before the backbone
    /// could answer it. Used for a request the client abandoned and for one
    /// that never reached the worker at all: in both cases the outcome is
    /// unknown, which for a submission means in doubt.
    pub fn failed(call: &Call, error: RequestError) -> Self {
        match call {
            Call::Snapshot => Reply::Snapshot(Err(error)),
            Call::Submit(_) => Reply::Submit(Err(error)),
            Call::InputStatus(_) => Reply::InputStatus(Err(error)),
            Call::Drive => Reply::Drive(Err(error)),
            Call::Recover => Reply::Recover(Err(error)),
            Call::Verify => Reply::Verify(Err(error)),
        }
    }
}

/// Identifies one in-flight exchange.
///
/// A client that stops waiting for a reply does not stop the worker from
/// eventually producing one, and acting on that reply would mean acting on an
/// exchange already reported as broken. Comparing tickets is how the late
/// answer is recognised and dropped.
#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub struct Ticket(u64);

/// State the client thread and the transport worker both read.
struct Shared {
    /// Set when the client is going away. Closing the call channel is not
    /// enough on its own: a channel delivers what is already queued before it
    /// reports itself closed, so a request issued moments before the client
    /// quits is still picked up, still spawns a service, and still waits for a
    /// reply nobody will read. This is checked before starting an exchange and
    /// again as soon as a service exists, which between them leave no window
    /// where a new service outlives the client that asked for it.
    stopping: AtomicBool,
    driving: AtomicBool,
    /// Whether the current `driving` value came out of a backbone snapshot.
    /// `Call::Drive` sets `driving` before the request and, per `Harness::begin`,
    /// leaves it set even when the reply is lost, so between that request and
    /// the next successful snapshot the flag is the client's assumption, not
    /// the backbone's answer. Clients that paint the state must not present
    /// the two as the same thing.
    drive_confirmed: AtomicBool,
    /// The process id of the live service, published so a caller whose reply
    /// never came can end the exchange from outside the blocked read. The
    /// worker clears it *before* reaping, never after, so a pid read from here
    /// always names a process the worker has not yet waited for -- signalling a
    /// pid the system had since handed to somebody else is the one way this
    /// could do harm.
    pid: Mutex<Option<u32>>,
}

struct Transport {
    calls: Sender<(Ticket, Call)>,
    replies: Receiver<(Ticket, Reply)>,
    worker: Option<JoinHandle<()>>,
}

/// What a bounded wait for a reply came back with.
#[derive(Debug)]
pub enum Waited {
    /// A reply arrived, for whichever ticket it names.
    Reply(Ticket, Reply),
    /// The full timeout elapsed with the transport alive. Waiting again is
    /// coherent; whether it is wise is the caller's deadline policy.
    TimedOut,
    /// There is nothing to wait on: the transport was never opened, was torn
    /// down, or its worker died. No reply will ever arrive, so waiting again
    /// answers in zero time -- a caller treating this as a timeout tick spins.
    Gone,
}

pub struct Harness {
    cli: PathBuf,
    database: PathBuf,
    session: String,
    shared: Arc<Shared>,
    transport: Mutex<Option<Transport>>,
    /// Replies the client thread produced itself, because the request never
    /// reached the worker. They arrive through `poll` like any other, so a
    /// caller has exactly one place to learn what became of a ticket.
    mailbox: Mutex<VecDeque<(Ticket, Reply)>>,
    next_ticket: AtomicU64,
}

impl Harness {
    pub fn new(cli: PathBuf, database: PathBuf, session: String) -> Self {
        Self {
            cli,
            database,
            session,
            shared: Arc::new(Shared {
                driving: AtomicBool::new(false),
                drive_confirmed: AtomicBool::new(false),
                stopping: AtomicBool::new(false),
                pid: Mutex::new(None),
            }),
            transport: Mutex::new(None),
            mailbox: Mutex::new(VecDeque::new()),
            next_ticket: AtomicU64::new(0),
        }
    }

    pub fn initialize(&self, workspace: &Path, model: &str) -> Result<String, String> {
        if lock(&self.transport).is_some() {
            return Err("cannot initialize after opening the session service".to_owned());
        }
        self.run([
            OsString::from("init"),
            self.database.as_os_str().to_owned(),
            OsString::from(&self.session),
            workspace.as_os_str().to_owned(),
            OsString::from(model),
        ])
    }

    /// Hand a request to the transport and return immediately.
    ///
    /// Nothing here waits on the backbone. That is the whole point: the caller
    /// is a render loop, and a loop that blocks on a provider call stops
    /// drawing and stops reading keys for as long as the call takes.
    pub fn begin(&self, call: Call) -> Ticket {
        let ticket = Ticket(self.next_ticket.fetch_add(1, Ordering::Relaxed));
        if matches!(call, Call::Drive) {
            // `drive` is a mutating request without an input id, so a lost
            // reply cannot be settled the way a submission can. It is safe to
            // retry anyway: the recovery it may run is conditioned on
            // `needs-recovery?` and the driving flag is a set rather than an
            // increment.
            //
            // What a lost reply does leave behind is an unknown driver state,
            // and the two ways to be wrong about it are not equal. Assuming the
            // driver started costs a faster refresh interval until the next
            // snapshot corrects it; assuming it did not costs a stalled-looking
            // session. So the flag is set here, optimistically, and only a
            // later snapshot reconfirms it.
            self.shared.drive_confirmed.store(false, Ordering::Release);
            self.shared.driving.store(true, Ordering::Release);
        }
        let mut transport = lock(&self.transport);
        if transport.is_none() {
            match self.open() {
                Ok(opened) => *transport = Some(opened),
                Err(error) => {
                    // No worker means no request was written, so the outcome is
                    // known: nothing was applied.
                    drop(transport);
                    self.deliver(ticket, Reply::failed(&call, RequestError::Refused(error)));
                    return ticket;
                }
            }
        }
        let sender = transport.as_ref().expect("transport opened");
        if sender.calls.send((ticket, call.clone())).is_err() {
            // The worker is gone, which it only is if it panicked. Nothing
            // reached the pipe, so this too is a refusal rather than a doubt.
            *transport = None;
            drop(transport);
            self.deliver(
                ticket,
                Reply::failed(
                    &call,
                    RequestError::Refused("the nom service transport stopped".to_owned()),
                ),
            );
        }
        ticket
    }

    /// Take the next reply, if one has arrived. Never blocks.
    pub fn poll(&self) -> Option<(Ticket, Reply)> {
        if let Some(entry) = lock(&self.mailbox).pop_front() {
            return Some(entry);
        }
        lock(&self.transport).as_ref()?.replies.try_recv().ok()
    }

    /// Wait up to `timeout` for the next reply. For callers with no frames to
    /// draw; the interactive loop uses `poll`.
    ///
    /// The three outcomes are distinct on purpose. "The timeout elapsed" and
    /// "there is no channel left to wait on" both used to come back as `None`,
    /// and the second returns immediately -- so a caller looping on `None`
    /// until a deadline (`App::settle`) burned a core for the whole 120 s
    /// service deadline the moment the worker died, doing nothing.
    pub fn wait(&self, timeout: Duration) -> Waited {
        if let Some((ticket, reply)) = lock(&self.mailbox).pop_front() {
            return Waited::Reply(ticket, reply);
        }
        let transport = lock(&self.transport);
        let Some(transport) = transport.as_ref() else {
            return Waited::Gone;
        };
        match transport.replies.recv_timeout(timeout) {
            Ok((ticket, reply)) => Waited::Reply(ticket, reply),
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => Waited::TimedOut,
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => Waited::Gone,
        }
    }

    /// End the exchange the worker is waiting on, by ending the service that
    /// owes the reply.
    ///
    /// This exists because the worker cannot time itself out: it is parked
    /// inside a read, and a deadline checked between reads never comes round
    /// again. Killing the process makes that read return, which is what turns
    /// the deadline from a hope into a bound. Everything the service may have
    /// committed before it died is still committed -- the caller must treat the
    /// abandoned request as in doubt, not as refused.
    pub fn abandon(&self) {
        let pid = lock(&self.shared.pid);
        if let Some(pid) = *pid {
            // SAFETY: `pid` names a process this client spawned and the worker
            // has not yet reaped, so it cannot have been reassigned.
            unsafe {
                libc::kill(pid as libc::pid_t, libc::SIGKILL);
            }
        }
    }

    /// Make one request and wait for its answer.
    ///
    /// The interactive client never calls this. It is for callers that have
    /// nothing else to do until the reply arrives -- `--check`, and tests --
    /// and it is built from `begin` and `wait` rather than beside them, so
    /// there is one transport and not two.
    pub fn blocking(&self, call: Call) -> Reply {
        let ticket = self.begin(call.clone());
        loop {
            match self.wait(SERVICE_DEADLINE) {
                Waited::Reply(answered, reply) if answered == ticket => return reply,
                // An answer to a request an earlier caller abandoned.
                Waited::Reply(..) => continue,
                Waited::TimedOut => {
                    self.abandon();
                    return Reply::failed(
                        &call,
                        RequestError::Broken(format!(
                            "nom service did not answer within {SERVICE_DEADLINE:?}"
                        )),
                    );
                }
                Waited::Gone => {
                    return Reply::failed(
                        &call,
                        RequestError::Broken(
                            "the nom service transport closed before answering".to_owned(),
                        ),
                    );
                }
            }
        }
    }

    pub fn snapshot(&self) -> Result<Snapshot, RequestError> {
        match self.blocking(Call::Snapshot) {
            Reply::Snapshot(result) => result,
            other => Err(mismatched(&other)),
        }
    }

    /// Issue a mutating request under its own input id.
    ///
    /// A successful exchange is not a successful submission. The service
    /// reports `ok` whenever it managed to answer at all, so a rejection, an
    /// idempotency conflict, and a durable acceptance arrive identically; the
    /// backbone's own verdict is inside the reply and is what this returns.
    pub fn submit(&self, submission: &Submission) -> Result<Applied, RequestError> {
        match self.blocking(Call::Submit(submission.clone())) {
            Reply::Submit(result) => result,
            other => Err(mismatched(&other)),
        }
    }

    /// Ask what became of an input id. This is how a client resolves a
    /// submission whose reply it never saw: the backbone knows whether the id
    /// was applied, and answering from the durable binding is the only way to
    /// tell that apart from a request that never arrived.
    pub fn input_status(&self, input_id: &str) -> Result<InputStatus, RequestError> {
        match self.blocking(Call::InputStatus(input_id.to_owned())) {
            Reply::InputStatus(result) => result,
            other => Err(mismatched(&other)),
        }
    }

    pub fn recover(&self) -> Result<(), RequestError> {
        match self.blocking(Call::Recover) {
            Reply::Recover(result) => result,
            other => Err(mismatched(&other)),
        }
    }

    pub fn verify(&self) -> Result<String, RequestError> {
        match self.blocking(Call::Verify) {
            Reply::Verify(result) => result,
            other => Err(mismatched(&other)),
        }
    }

    /// Start the driver, reporting whether this call is what started it.
    pub fn start_drive(&self) -> Result<bool, RequestError> {
        let was_driving = self.drive_running();
        match self.blocking(Call::Drive) {
            Reply::Drive(result) => result.map(|()| !was_driving),
            other => Err(mismatched(&other)),
        }
    }

    pub fn drive_running(&self) -> bool {
        self.shared.driving.load(Ordering::Acquire)
    }

    /// Whether `drive_running` is the backbone's own answer, carried by the
    /// last successful snapshot. False means the flag is an assumption: the
    /// `drive` reply may have been lost, or no snapshot has landed yet.
    pub fn drive_confirmed(&self) -> bool {
        self.shared.drive_confirmed.load(Ordering::Acquire)
    }

    fn deliver(&self, ticket: Ticket, reply: Reply) {
        lock(&self.mailbox).push_back((ticket, reply));
    }

    fn open(&self) -> Result<Transport, String> {
        let (call_sender, call_receiver) = channel::<(Ticket, Call)>();
        let (reply_sender, reply_receiver) = channel::<(Ticket, Reply)>();
        let cli = self.cli.clone();
        let database = self.database.clone();
        let session = self.session.clone();
        let shared = Arc::clone(&self.shared);
        let worker = std::thread::Builder::new()
            .name("nom-service".to_owned())
            .spawn(move || serve(cli, database, session, shared, call_receiver, reply_sender))
            .map_err(|error| format!("could not start the nom service transport: {error}"))?;
        Ok(Transport {
            calls: call_sender,
            replies: reply_receiver,
            worker: Some(worker),
        })
    }

    fn run<I, S>(&self, arguments: I) -> Result<String, String>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<OsStr>,
    {
        let output = Command::new(&self.cli)
            .args(arguments)
            .stdin(Stdio::null())
            .output()
            .map_err(|error| format!("could not run {}: {error}", self.cli.display()))?;
        command_result(
            output.status.success(),
            String::from_utf8_lossy(&output.stdout).into_owned(),
            String::from_utf8_lossy(&output.stderr).into_owned(),
        )
    }
}

impl Harness {
    /// Test seam: install a transport whose worker is gone. The calls side
    /// stays connected (the returned receiver keeps it alive) so `begin` can
    /// still hand a request over; the replies side is already disconnected,
    /// which is exactly the shape a dead worker leaves behind.
    #[cfg(test)]
    pub(crate) fn install_severed_transport(&self) -> Receiver<(Ticket, Call)> {
        let (calls, calls_receiver) = channel();
        let (_replies_sender, replies) = channel();
        *lock(&self.transport) = Some(Transport {
            calls,
            replies,
            worker: None,
        });
        calls_receiver
    }
}

impl Drop for Harness {
    fn drop(&mut self) {
        let Some(transport) = lock(&self.transport).take() else {
            return;
        };
        // Closing the call channel is not enough to make the join below finite.
        // A worker parked in a read that will never complete never sees the
        // close, and a channel hands over whatever is already queued before it
        // reports itself closed -- so a request issued a moment ago would still
        // be started, and still be waited for. The flag stops new work and the
        // kill ends work already in flight.
        self.shared.stopping.store(true, Ordering::Release);
        self.abandon();
        let Transport {
            calls,
            replies,
            worker,
        } = transport;
        drop(calls);
        drop(replies);
        if let Some(worker) = worker {
            let _ = worker.join();
        }
    }
}

/// A lock this client cannot usefully fail to take.
///
/// Every one of these guards data the worker only touches in ways that cannot
/// panic while holding it, so poisoning would mean the client thread panicked
/// mid-update and is already unwinding. Recovering the value keeps a second
/// panic out of `Drop`.
fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn mismatched(reply: &Reply) -> RequestError {
    RequestError::Broken(format!(
        "the nom service transport answered the wrong request: {reply:?}"
    ))
}

/// The transport worker. One long-lived thread owns the service process, so
/// every wait on the backbone happens here and none of it happens on the
/// thread that draws frames.
fn serve(
    cli: PathBuf,
    database: PathBuf,
    session: String,
    shared: Arc<Shared>,
    calls: Receiver<(Ticket, Call)>,
    replies: Sender<(Ticket, Reply)>,
) {
    let mut service: Option<Service> = None;
    while let Ok((ticket, call)) = calls.recv() {
        if shared.stopping.load(Ordering::Acquire) {
            break;
        }
        let reply = answer(&cli, &database, &session, &shared, &mut service, &call);
        if replies.send((ticket, reply)).is_err() {
            break;
        }
    }
    retire(&shared, &mut service);
}

fn retire(shared: &Shared, service: &mut Option<Service>) {
    let Some(mut service) = service.take() else {
        return;
    };
    // Unpublish before reaping, never after: a caller that reads a pid must be
    // reading one whose process has not yet been waited for.
    *lock(&shared.pid) = None;
    service.shutdown();
}

fn answer(
    cli: &Path,
    database: &Path,
    session: &str,
    shared: &Shared,
    service: &mut Option<Service>,
    call: &Call,
) -> Reply {
    let outcome = exchange(cli, database, session, shared, service, call);
    match call {
        Call::Snapshot => Reply::Snapshot(outcome.and_then(|value| read_snapshot(shared, &value))),
        Call::Submit(_) => Reply::Submit(outcome.and_then(|value| read_submitted(&value))),
        Call::InputStatus(input) => {
            Reply::InputStatus(outcome.and_then(|value| read_input_status(input, &value)))
        }
        Call::Drive => Reply::Drive(outcome.map(|_| ())),
        Call::Recover => Reply::Recover(outcome.map(|_| ())),
        Call::Verify => Reply::Verify(outcome.map(|value| value.to_string())),
    }
}

fn exchange(
    cli: &Path,
    database: &Path,
    session: &str,
    shared: &Shared,
    service: &mut Option<Service>,
    call: &Call,
) -> Result<Value, RequestError> {
    if service.is_none() {
        // Spawning fails before any request is written, so a session that
        // could not be opened has provably applied nothing.
        let opened =
            Service::spawn(cli, database, session, shared).map_err(RequestError::Refused)?;
        *service = Some(opened);
    }
    let (command, arguments) = call.wire();
    let outcome = service
        .as_mut()
        .expect("service opened")
        .request(command, arguments, shared);
    // A broken exchange leaves the pipes in an unknown state and, until this
    // existed, left the dead service in the slot so that every later request
    // failed against the same corpse. Retire it, so the next request opens a
    // fresh session and the client can ask what became of the input it is
    // unsure about.
    if let Err(RequestError::Broken(_)) = &outcome {
        retire(shared, service);
    }
    outcome
}

fn read_snapshot(shared: &Shared, response: &Value) -> Result<Snapshot, RequestError> {
    let fields = response
        .to_ref_vec()
        .ok_or_else(|| RequestError::Broken(format!("invalid session snapshot: {response}")))?;
    if fields.len() != 3 || fields[0].as_symbol() != Some("session-snapshot") {
        return Err(RequestError::Broken(format!(
            "invalid session snapshot: {response}"
        )));
    }
    let driving = fields[1].as_bool().ok_or_else(|| {
        RequestError::Broken("session snapshot has invalid driver state".to_owned())
    })?;
    shared.driving.store(driving, Ordering::Release);
    shared.drive_confirmed.store(true, Ordering::Release);
    parse_snapshot_value(fields[2]).map_err(RequestError::Broken)
}

fn read_submitted(response: &Value) -> Result<Applied, RequestError> {
    match submission_status(response) {
        Some("accepted") => Ok(Applied::Accepted),
        Some("duplicate") => Ok(Applied::Duplicate),
        // Everything else is the backbone declining. The fault-injection
        // statuses cannot arrive here: `service-dispatch` submits without a
        // fault mode.
        Some(status) => Err(RequestError::Refused(format!("{status}: {response}"))),
        None => Err(RequestError::Broken(format!(
            "unreadable submission result: {response}"
        ))),
    }
}

fn read_input_status(input_id: &str, response: &Value) -> Result<InputStatus, RequestError> {
    let fields = response
        .to_ref_vec()
        .ok_or_else(|| RequestError::Broken(format!("invalid input status: {response}")))?;
    if fields.len() < 3
        || fields[0].as_symbol() != Some("input-status")
        || fields[1].as_str() != Some(input_id)
    {
        return Err(RequestError::Broken(format!(
            "invalid input status: {response}"
        )));
    }
    match fields[2].as_symbol() {
        Some("absent") if fields.len() == 3 => Ok(InputStatus::Absent),
        Some("applied") if fields.len() == 6 => Ok(InputStatus::Applied {
            result: fields[4].to_string(),
        }),
        _ => Err(RequestError::Broken(format!(
            "invalid input status: {response}"
        ))),
    }
}

#[cfg(test)]
mod wait_tests {
    use super::*;
    use std::path::PathBuf;

    /// `Gone` answers in zero time and is not a timeout: the old Option
    /// return collapsed the two, and a caller looping on `None` until a
    /// deadline burned a core for the full 120 s the moment the worker died.
    #[test]
    fn a_dead_transport_reports_gone_not_a_timeout() {
        let harness = Harness::new(
            PathBuf::from("unused-nom"),
            PathBuf::from("unused.sqlite3"),
            "session:test".to_owned(),
        );
        let _calls = harness.install_severed_transport();
        let started = Instant::now();
        assert!(matches!(
            harness.wait(Duration::from_secs(30)),
            Waited::Gone
        ));
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "a dead transport must answer immediately"
        );
    }
}

fn command_result(success: bool, stdout: String, stderr: String) -> Result<String, String> {
    let output = stdout.trim().to_owned();
    let response_tag = lexpr::from_str(&output).ok().and_then(|value| {
        value.to_vec().and_then(|values| {
            values
                .first()
                .and_then(|value| value.as_symbol())
                .map(str::to_owned)
        })
    });
    if success && response_tag.is_some() && response_tag.as_deref() != Some("error") {
        Ok(output)
    } else {
        let stderr = stderr.trim();
        let malformed = success && response_tag.is_none();
        let detail = match (output.is_empty(), stderr.is_empty(), malformed) {
            (_, _, true) => format!("nom returned a noncanonical response: {output}"),
            (false, false, false) => format!("{output}\n{stderr}"),
            (false, true, false) => output,
            (true, false, false) => stderr.to_owned(),
            (true, true, false) => "harness command failed without output".to_owned(),
        };
        Err(detail)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_boundary_requires_tagged_canonical_output() {
        assert_eq!(
            command_result(true, "(submission accepted #f)\n".to_owned(), String::new())
                .expect("tagged response"),
            "(submission accepted #f)"
        );
        assert!(
            command_result(true, "not-a-list\n".to_owned(), String::new())
                .unwrap_err()
                .contains("noncanonical")
        );
        assert!(
            command_result(true, "(error \"refused\" ())\n".to_owned(), String::new()).is_err()
        );
        assert!(command_result(false, String::new(), "transport failed".to_owned()).is_err());
    }
}
