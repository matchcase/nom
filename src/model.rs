use lexpr::Value;

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Reaction {
    pub id: String,
    pub emoji: String,
    pub active: bool,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct ChatMessage {
    pub id: String,
    pub role: String,
    pub author: String,
    pub visibility: String,
    pub text: String,
    pub reactions: Vec<Reaction>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct DevelopmentEntry {
    pub sequence: i64,
    pub category: String,
    pub action: String,
    pub subject: String,
    pub state: String,
    pub details: String,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum PendingKind {
    Approval { execution_digest: String },
    Question { await_id: String },
    InDoubt,
    Unsettled,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PendingItem {
    pub id: String,
    pub kind: PendingKind,
    pub summary: String,
    /// The operation this item authorizes, one line per argument. Empty for
    /// items that authorize nothing. A grant is only meaningful if the operator
    /// can read what it executes, so this is rendered beside the decision.
    pub detail: Vec<String>,
}

/// How much of a growing section the snapshot carried.
///
/// A projection that silently sends its newest entries is indistinguishable
/// from one that sent everything, and a client that renders the first as the
/// second tells the operator the session is shorter than it is. The backbone
/// reports the split; this carries it to the frame.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct Window {
    pub kept: usize,
    pub dropped: usize,
}

impl Window {
    pub fn truncated(&self) -> bool {
        self.dropped > 0
    }

    /// How many entries the section holds, not how many this snapshot carried.
    pub fn total(&self) -> usize {
        self.kept + self.dropped
    }

    /// What to show beside a truncated list, or nothing when it is complete.
    pub fn note(&self) -> Option<String> {
        self.truncated().then(|| {
            format!(
                "earliest {} not shown · {} of {}",
                self.dropped,
                self.kept,
                self.kept + self.dropped
            )
        })
    }
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Snapshot {
    pub chat: Vec<ChatMessage>,
    pub chat_window: Window,
    pub development: Vec<DevelopmentEntry>,
    pub development_window: Window,
    pub pending: Vec<PendingItem>,
    pub head: i64,
    pub root_scope: String,
    pub budget_summary: String,
    pub blockers: String,
    /// Whether more than one parentless scope was present. The client picks the
    /// first as the root, and with more than one that choice is arbitrary --
    /// which matters because `cancel` acts on it, so an arbitrary pick cancels
    /// something other than what the help text promises.
    pub root_scope_ambiguous: bool,
}

fn list(value: &Value) -> Result<Vec<&Value>, String> {
    value
        .to_ref_vec()
        .ok_or_else(|| format!("expected proper list, received {value}"))
}

fn tagged<'a>(value: &'a Value, expected: &str) -> Result<Vec<&'a Value>, String> {
    let fields = list(value)?;
    match fields.first().and_then(|value| value.as_symbol()) {
        Some(actual) if actual == expected => Ok(fields),
        Some(actual) => Err(format!("expected {expected}, received {actual}")),
        None => Err(format!("expected tagged {expected} list")),
    }
}

fn atom(value: &Value) -> String {
    value
        .as_str()
        .or_else(|| value.as_symbol())
        .map(str::to_owned)
        .unwrap_or_else(|| value.to_string())
}

fn integer(value: &Value) -> Result<i64, String> {
    value
        .as_i64()
        .ok_or_else(|| format!("expected integer, received {value}"))
}

fn field<'a>(fields: &'a Value, name: &str) -> Option<&'a Value> {
    fields.to_ref_vec()?.into_iter().find_map(|candidate| {
        let pair = candidate.to_ref_vec()?;
        (pair.len() == 2 && pair[0].as_symbol() == Some(name)).then_some(pair[1])
    })
}

/// Read a `(window KEPT DROPPED)` header from a bounded section.
///
/// Absence is an error rather than a default. A missing window means the
/// backbone did not bound the section, and treating that as "nothing was
/// dropped" is exactly the silent-truncation failure the header exists to
/// prevent.
fn window(value: Option<&&Value>) -> Result<Window, String> {
    let fields = value
        .ok_or_else(|| "bounded section has no window".to_owned())
        .and_then(|value| list(value))?;
    if fields.len() != 3 || fields[0].as_symbol() != Some("window") {
        return Err(format!("invalid section window: {fields:?}"));
    }
    let kept = integer(fields[1])?;
    let dropped = integer(fields[2])?;
    if kept < 0 || dropped < 0 {
        return Err("section window has a negative count".to_owned());
    }
    Ok(Window {
        kept: kept as usize,
        dropped: dropped as usize,
    })
}

fn preview(value: &Value) -> String {
    let Ok(fields) = list(value) else {
        return value.to_string();
    };
    match fields.first().and_then(|value| value.as_symbol()) {
        Some("text") if fields.len() == 2 => fields[1]
            .as_str()
            .map(str::to_owned)
            .unwrap_or_else(|| fields[1].to_string()),
        Some("omitted") if fields.len() >= 3 => {
            format!("[… {} bytes; {}]", atom(fields[2]), atom(fields[1]))
        }
        Some("binary") if fields.len() >= 3 => {
            format!("[binary {} bytes; {}]", atom(fields[2]), atom(fields[1]))
        }
        _ => value.to_string(),
    }
}

fn parse_reactions(value: &Value) -> Vec<Reaction> {
    let Ok(wrapper) = tagged(value, "reactions") else {
        return Vec::new();
    };
    let Some(values) = wrapper.get(1).and_then(|value| value.to_ref_vec()) else {
        return Vec::new();
    };
    values
        .into_iter()
        .filter_map(|value| {
            let fields = tagged(value, "reaction").ok()?;
            (fields.len() >= 5).then(|| Reaction {
                id: atom(fields[1]),
                emoji: atom(fields[2]),
                active: fields[4].as_symbol() == Some("active"),
            })
        })
        .collect()
}

fn parse_chat(value: &Value) -> Result<(Vec<ChatMessage>, Window), String> {
    let chat = tagged(value, "chat")?;
    if chat.get(1).and_then(|value| value.as_i64()) != Some(5) {
        return Err("unsupported chat projection version".to_owned());
    }
    let window = window(chat.get(2))?;
    let entries = chat
        .get(3)
        .and_then(|value| value.to_ref_vec())
        .ok_or_else(|| "chat entries are not a list".to_owned())?;
    let messages: Result<Vec<ChatMessage>, String> = entries
        .into_iter()
        .map(|value| {
            let entry = tagged(value, "entry")?;
            if entry.len() != 12 {
                return Err(format!("invalid chat entry width: {}", entry.len()));
            }
            Ok(ChatMessage {
                id: atom(entry[1]),
                role: atom(entry[4]),
                author: atom(entry[6]),
                visibility: atom(entry[8]),
                text: preview(entry[10]),
                reactions: parse_reactions(entry[11]),
            })
        })
        .collect();
    Ok((messages?, window))
}

fn parse_development(value: &Value) -> Result<(Vec<DevelopmentEntry>, Window), String> {
    let development = tagged(value, "development")?;
    if development.get(1).and_then(|value| value.as_i64()) != Some(4) {
        return Err("unsupported development projection version".to_owned());
    }
    let window = window(development.get(2))?;
    let entries = development
        .get(3)
        .and_then(|value| value.to_ref_vec())
        .ok_or_else(|| "development entries are not a list".to_owned())?;
    let parsed: Result<Vec<DevelopmentEntry>, String> = entries
        .into_iter()
        .map(|value| {
            let entry = tagged(value, "entry")?;
            if entry.len() != 10 {
                return Err(format!("invalid development entry width: {}", entry.len()));
            }
            Ok(DevelopmentEntry {
                sequence: integer(entry[1])?,
                category: atom(entry[3]),
                action: atom(entry[4]),
                subject: entry[5].to_string(),
                state: atom(entry[7]),
                details: entry[8].to_string(),
            })
        })
        .collect();
    Ok((parsed?, window))
}

/// Render the operation an approval authorizes: the tool, its containment and
/// effects, and every normalized argument. File content and patches are
/// content-addressed refs, so this stays bounded.
fn operation_detail(fields: &Value) -> Vec<String> {
    let Some(operation) = field(fields, "operation") else {
        return Vec::new();
    };
    let Some(tool) = field(operation, "tool").map(atom) else {
        return Vec::new();
    };
    let mut lines = vec![format!(
        "{tool}  effects {}  containment {}",
        field(operation, "effects").map(atom).unwrap_or_default(),
        field(operation, "containment")
            .map(atom)
            .unwrap_or_default(),
    )];
    if let Some(entries) = field(operation, "args").and_then(|args| args.to_ref_vec()) {
        for entry in entries {
            if let Some(pair) = entry.to_ref_vec()
                && pair.len() == 2
            {
                lines.push(format!("{} = {}", atom(pair[0]), atom(pair[1])));
            }
        }
    }
    lines
}

fn entity_item(
    value: &Value,
    expected: &str,
    kind: PendingKind,
    detail: Vec<String>,
) -> Result<PendingItem, String> {
    let entity = value
        .to_ref_vec()
        .ok_or_else(|| format!("malformed pending {expected}: {value}"))?;
    if entity.len() != 5 {
        return Err(format!(
            "invalid pending {expected} width: {}",
            entity.len()
        ));
    }
    if entity[0].as_symbol() != Some(expected) {
        return Err(format!(
            "pending {expected} group contains {}",
            atom(entity[0])
        ));
    }
    let id = atom(entity[1]);
    Ok(PendingItem {
        summary: format!("{} · {}", atom(entity[0]), atom(entity[3])),
        id,
        kind,
        detail,
    })
}

fn parse_pending_group(
    pending: &[&Value],
    name: &str,
    entity_kind: &str,
    parse_kind: impl Fn(&Value) -> Result<PendingKind, String>,
) -> Result<Vec<PendingItem>, String> {
    let Some(wrapper) = pending.iter().find_map(|candidate| {
        let values = candidate.to_ref_vec()?;
        (values.first()?.as_symbol() == Some(name)).then_some(values)
    }) else {
        return Err(format!("pending projection omitted {name}"));
    };
    if wrapper.len() != 2 {
        return Err(format!("invalid pending {name} group width"));
    }
    let entities = wrapper[1]
        .to_ref_vec()
        .ok_or_else(|| format!("pending {name} value is not a list"))?;
    entities
        .into_iter()
        .map(|entity| {
            let fields = entity
                .to_ref_vec()
                .ok_or_else(|| format!("malformed pending {entity_kind}: {entity}"))?;
            let properties = fields
                .get(4)
                .ok_or_else(|| format!("pending {entity_kind} has no fields"))?;
            entity_item(
                entity,
                entity_kind,
                parse_kind(properties)?,
                operation_detail(properties),
            )
        })
        .collect()
}

fn parse_pending(value: &Value) -> Result<Vec<PendingItem>, String> {
    let pending = tagged(value, "pending")?;
    if pending.get(1).and_then(|value| value.as_i64()) != Some(2) {
        return Err("unsupported pending projection version".to_owned());
    }
    let mut result = parse_pending_group(&pending[2..], "approvals", "approval", |fields| {
        let execution_digest = field(fields, "execution-digest")
            .map(atom)
            .filter(|value| !value.is_empty())
            .ok_or_else(|| "pending approval has no execution digest".to_owned())?;
        Ok(PendingKind::Approval { execution_digest })
    })?;
    result.extend(parse_pending_group(
        &pending[2..],
        "questions",
        "question",
        |fields| {
            let await_id = field(fields, "await")
                .map(atom)
                .filter(|value| !value.is_empty())
                .ok_or_else(|| "pending question has no await identity".to_owned())?;
            Ok(PendingKind::Question { await_id })
        },
    )?);
    result.extend(parse_pending_group(
        &pending[2..],
        "in-doubt",
        "effect-attempt",
        |_| Ok(PendingKind::InDoubt),
    )?);
    result.extend(parse_pending_group(
        &pending[2..],
        "unsettled",
        "reservation",
        |_| Ok(PendingKind::Unsettled),
    )?);
    Ok(result)
}

fn parse_status(value: &Value, snapshot: &mut Snapshot) -> Result<(), String> {
    let status = tagged(value, "status")?;
    if status.get(1).and_then(|value| value.as_i64()) != Some(2) {
        return Err("unsupported status projection version".to_owned());
    }
    for item in &status[2..] {
        let Some(fields) = item.to_ref_vec() else {
            continue;
        };
        match fields.first().and_then(|value| value.as_symbol()) {
            Some("head") if fields.len() == 2 => snapshot.head = integer(fields[1])?,
            // Read from `scopes`, which is complete, rather than from
            // `protocol`, which is bounded. Scanning a truncated list for the
            // root scope would make cancellation available or not depending on
            // how long the session had been running.
            Some("scopes") if fields.len() == 2 => {
                if let Some(entities) = fields[1].to_ref_vec() {
                    for entity in entities {
                        let Some(summary) = entity.to_ref_vec() else {
                            continue;
                        };
                        if summary.len() == 5
                            && summary[0].as_symbol() == Some("scope")
                            && field(summary[4], "parent").and_then(Value::as_bool) == Some(false)
                        {
                            // Every parentless scope is examined rather than
                            // stopping at the first, because whether there is
                            // more than one is the thing worth knowing.
                            if snapshot.root_scope.is_empty() {
                                snapshot.root_scope = atom(summary[1]);
                            } else {
                                snapshot.root_scope_ambiguous = true;
                            }
                        }
                    }
                }
            }
            _ => {}
        }
    }
    // Found by its tag, not by position. `status.last()` happened to be the
    // blockers today and would silently become whatever was appended next.
    snapshot.blockers = status
        .iter()
        .find(|value| {
            value
                .to_ref_vec()
                .and_then(|fields| fields.first().and_then(|tag| tag.as_symbol()))
                == Some("blockers")
        })
        .map(|value| value.to_string())
        .unwrap_or_default();
    Ok(())
}

fn parse_cost(value: &Value, snapshot: &mut Snapshot) -> Result<(), String> {
    let cost = tagged(value, "cost")?;
    if cost.get(1).and_then(|value| value.as_i64()) != Some(2) {
        return Err("unsupported cost projection version".to_owned());
    }
    snapshot.budget_summary = cost
        .get(2)
        .map(|value| value.to_string())
        .unwrap_or_default();
    Ok(())
}

pub fn parse_snapshot(input: &str) -> Result<Snapshot, String> {
    let value: Value =
        lexpr::from_str(input).map_err(|error| format!("invalid harness response: {error}"))?;
    parse_snapshot_value(&value)
}

/// Parse a snapshot that is already a decoded `Value`. The service transport
/// decodes the reply before the snapshot can be identified inside it, so
/// re-encoding that fragment to a string only to decode it again would parse
/// every byte of every snapshot twice per refresh.
pub fn parse_snapshot_value(value: &Value) -> Result<Snapshot, String> {
    let snapshot_value = tagged(value, "snapshot")?;
    if snapshot_value.get(1).and_then(|value| value.as_i64()) != Some(1) {
        return Err("unsupported snapshot version".to_owned());
    }
    if snapshot_value.len() != 7 {
        return Err(format!("invalid snapshot width: {}", snapshot_value.len()));
    }
    let (chat, chat_window) = parse_chat(snapshot_value[2])?;
    let (development, development_window) = parse_development(snapshot_value[3])?;
    let mut snapshot = Snapshot {
        chat,
        chat_window,
        development,
        development_window,
        pending: parse_pending(snapshot_value[6])?,
        ..Snapshot::default()
    };
    parse_status(snapshot_value[4], &mut snapshot)?;
    parse_cost(snapshot_value[5], &mut snapshot)?;
    if snapshot.root_scope.is_empty() {
        return Err("status projection has no root scope".to_owned());
    }
    Ok(snapshot)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"
      (snapshot 1
        (chat 5 (window 1 12)
          ((entry "message:1" "node:1" raw user relationship "user" trusted
             active (artifact-ref "d" 5 "text/plain") (text "hello")
             (reactions ((reaction "reaction:1" "👍" "local" active #f))))))
        (development 4 (window 1 0)
          ((entry 4 "event:4" provider transitioned
             (provider-attempt "provider:1") 1 completed
             ((outcome success)) ())))
        (status 2 (session "session:test") (head 4)
          (scopes
            ((scope "scope:root" 0 active ((parent #f) (reason #f)))))
          (protocol (window 1 3)
            ((scope "scope:root" 0 active ((parent #f) (reason #f)))))
          (blockers (approval "approval:1")))
        (cost 2 (budget (budget "budget:1" 2 active
          ((session-ceiling 100) (reserved 10))))
          (reservations (window 0 0) ()) (usage (window 0 0) ()))
        (pending 2
          (approvals
            ((approval "approval:1" 0 waiting
              ((execution-digest "sha256:abc")
               (operation
                 ((tool write-file)
                  (schema "nom.write-file.v1")
                  (args ((path "src/main.rs") (content (artifact "sha256:def" 12))))
                  (effects (write-fs))
                  (containment workspace)))))))
          (questions
            ((question "question:1" 0 open ((await "await:1")))))
          (in-doubt ())
          (unsettled ())))"#;

    /// The other half of finding blockers by tag: an entry under any other
    /// tag -- including the old `(blocked ...)` spelling -- must not be
    /// mistaken for them.
    #[test]
    fn a_mistagged_status_entry_is_not_the_blockers() {
        let changed = SAMPLE.replacen("(blockers ", "(blocked ", 1);
        let snapshot = parse_snapshot(&changed).expect("snapshot should parse");
        assert!(
            snapshot.blockers.is_empty(),
            "a mistagged entry was captured: {:?}",
            snapshot.blockers
        );
    }

    #[test]
    fn parses_versioned_snapshot() {
        let snapshot = parse_snapshot(SAMPLE).expect("snapshot should parse");
        assert_eq!(snapshot.head, 4);
        assert_eq!(snapshot.root_scope, "scope:root");
        // Found by its tag. The fixture used to carry the old `(blocked ...)`
        // spelling, so this guard ran against nothing: the field parsed empty
        // and the assertion below could not have been written.
        assert!(
            snapshot.blockers.contains("approval:1"),
            "blockers not captured: {:?}",
            snapshot.blockers
        );
        assert_eq!(snapshot.chat[0].text, "hello");
        assert_eq!(snapshot.chat[0].reactions[0].emoji, "👍");
        // The operation an approval authorizes must reach the client, or the
        // grant it gates is uninformed.
        let approval = &snapshot.pending[0];
        assert!(
            approval.detail[0].contains("write-file")
                && approval.detail[0].contains("containment workspace"),
            "{:?}",
            approval.detail
        );
        assert!(
            approval
                .detail
                .iter()
                .any(|line| line == "path = src/main.rs"),
            "{:?}",
            approval.detail
        );
        assert_eq!(snapshot.development[0].category, "provider");
        // A bounded section reports what it left out, and the client keeps it:
        // rendering 1 of 13 messages as though it were the whole conversation
        // is the failure the window exists to prevent.
        assert_eq!(
            snapshot.chat_window,
            Window {
                kept: 1,
                dropped: 12
            }
        );
        assert_eq!(
            snapshot.chat_window.note().as_deref(),
            Some("earliest 12 not shown · 1 of 13")
        );
        assert!(!snapshot.development_window.truncated());
        assert_eq!(snapshot.development_window.note(), None);
        assert_eq!(snapshot.pending.len(), 2);
        assert_eq!(
            snapshot.pending[0].kind,
            PendingKind::Approval {
                execution_digest: "sha256:abc".to_owned()
            }
        );
        assert_eq!(
            snapshot.pending[1].kind,
            PendingKind::Question {
                await_id: "await:1".to_owned()
            }
        );
    }

    #[test]
    fn parses_an_already_decoded_snapshot_value() {
        let value: Value = lexpr::from_str(SAMPLE).expect("sample parses");
        let snapshot = parse_snapshot_value(&value).expect("snapshot should parse");
        assert_eq!(snapshot.head, 4);
        assert_eq!(snapshot.root_scope, "scope:root");
        assert_eq!(snapshot.chat[0].text, "hello");
        assert_eq!(snapshot.development[0].category, "provider");
        assert_eq!(snapshot.pending.len(), 2);
    }

    #[test]
    fn rejects_projection_drift() {
        let changed = SAMPLE.replacen("(chat 5", "(chat 6", 1);
        assert_eq!(
            parse_snapshot(&changed).unwrap_err(),
            "unsupported chat projection version"
        );
    }

    /// A bounded section without its window is refused rather than read as
    /// complete. Silently defaulting to "nothing dropped" would let a
    /// projection that stopped reporting truncation be rendered as the whole
    /// session, which is the failure the header exists to prevent.
    #[test]
    fn a_bounded_section_without_a_window_is_refused() {
        let changed = SAMPLE.replacen("(chat 5 (window 1 12)", "(chat 5", 1);
        assert!(
            parse_snapshot(&changed)
                .unwrap_err()
                .contains("invalid section window"),
            "{:?}",
            parse_snapshot(&changed)
        );
        let changed = SAMPLE.replacen("(window 1 0)", "(window 1)", 1);
        assert!(
            parse_snapshot(&changed)
                .unwrap_err()
                .contains("invalid section window"),
            "{:?}",
            parse_snapshot(&changed)
        );
    }
}
