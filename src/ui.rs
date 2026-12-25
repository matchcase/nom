use std::time::Duration;

use ratatui::Frame;
use ratatui::layout::{Constraint, Direction, Layout, Position, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span, Text};
use ratatui::widgets::{
    Block, BorderType, Borders, Clear, List, ListItem, ListState, Paragraph, Wrap,
};
use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

use crate::app::{App, Focus};
use crate::model::{ChatMessage, DevelopmentEntry, PendingItem, PendingKind, Window};

const ACCENT: Color = Color::Rgb(125, 211, 252);
const MUTED: Color = Color::Rgb(148, 163, 184);
const SUCCESS: Color = Color::Rgb(134, 239, 172);
const WARNING: Color = Color::Rgb(253, 224, 71);

/// Most operations have a handful of arguments; a pathological one must not
/// consume the panes.
const MAXIMUM_PENDING_DETAIL: usize = 6;

pub fn render(frame: &mut Frame<'_>, app: &mut App) {
    let composer_height = app.composer.as_ref().map(|_| 6).unwrap_or(0);
    // The pending bar grows to carry the operation an approval authorizes. A
    // grant the operator cannot read is not an authorization.
    let pending_height = 1 + app
        .snapshot
        .pending
        .get(app.pending_selected)
        .map(|item| item.detail.len().min(MAXIMUM_PENDING_DETAIL))
        .unwrap_or(0)
        // The row count is unbounded (a detail list can outgrow a u16 frame);
        // a bare `as u16` panics in debug and wraps in release, either way
        // mangling the layout, so clamp to what a terminal could ever be.
        .min(u16::MAX as usize) as u16;
    let rows = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(1),
            Constraint::Min(8),
            Constraint::Length(pending_height),
            Constraint::Length(1),
            Constraint::Length(composer_height),
        ])
        .split(frame.area());

    render_header(frame, app, rows[0]);
    render_panes(frame, app, rows[1]);
    render_pending(frame, app, rows[2]);
    render_footer(frame, app, rows[3]);
    if composer_height > 0 {
        render_composer(frame, app, rows[4]);
    }
    if app.show_help {
        render_help(frame);
    }
}

/// Frames of the in-flight indicator. It is animated because a still glyph and
/// a frozen client look identical, and telling those apart is exactly what the
/// operator needs from it.
const SPINNER: [&str; 4] = ["⠋", "⠙", "⠹", "⠸"];

fn spinner_frame(elapsed: Duration) -> usize {
    (elapsed.as_millis() / 120) as usize % SPINNER.len()
}

fn render_header(frame: &mut Frame<'_>, app: &mut App, area: Rect) {
    // `drive_running` alone cannot tell a snapshot-confirmed state from the
    // optimistic flag `start_drive` leaves behind when a reply is lost
    // (see its doc comment). Painting both as a solid "driving" would
    // present the client's guess as backbone truth.
    let driving = match (app.harness.drive_running(), app.harness.drive_confirmed()) {
        (true, true) => Span::styled(" ● driving", Style::default().fg(SUCCESS)),
        (true, false) => Span::styled(" ◐ driving?", Style::default().fg(WARNING)),
        (false, true) => Span::styled(" ○ quiescent", Style::default().fg(MUTED)),
        (false, false) => Span::styled(" ◌ quiescent?", Style::default().fg(MUTED)),
    };
    let mut header = vec![
        Span::styled(
            " nom ",
            Style::default()
                .fg(Color::Black)
                .bg(ACCENT)
                .add_modifier(Modifier::BOLD),
        ),
        // The counts are the session's, not the frame's. `chat.len()` is what
        // this snapshot carried, which after truncation is smaller than what
        // the session holds, and a header that shrinks as a conversation grows
        // would be actively misleading.
        Span::raw(format!(
            "  head {}  ·  {} chat  ·  {} work",
            app.snapshot.head,
            app.snapshot.chat_window.total(),
            app.snapshot.development_window.total()
        )),
        driving,
    ];
    // A cost-metering harness is only inspectable if the budget it enforces
    // is on screen; both fields are raw datums, so keep them truncated to
    // whatever the header row can still hold.
    if !app.snapshot.budget_summary.is_empty() {
        header.push(Span::styled(
            format!("  ·  {}", app.snapshot.budget_summary),
            Style::default().fg(MUTED),
        ));
    }
    if !app.snapshot.blockers.is_empty() {
        header.push(Span::styled(
            format!("  ·  {}", app.snapshot.blockers),
            Style::default().fg(WARNING),
        ));
    }
    // What the client is waiting on, and for how long. The transport no longer
    // blocks the loop, so a slow backbone is now indistinguishable from an idle
    // one unless the wait is on screen -- and a client that looks idle while it
    // is mid-request is one the operator will press the key on twice.
    if let Some((label, elapsed)) = app.working() {
        header.push(Span::styled(
            format!(
                "  ·  {} {label} {:.0}s",
                SPINNER[spinner_frame(elapsed)],
                elapsed.as_secs_f64()
            ),
            Style::default().fg(ACCENT),
        ));
    }
    frame.render_widget(Paragraph::new(Line::from(header)), area);
}

fn render_panes(frame: &mut Frame<'_>, app: &mut App, area: Rect) {
    let panes = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Percentage(50), Constraint::Percentage(50)])
        .split(area);
    render_chat(frame, app, panes[0]);
    render_development(frame, app, panes[1]);
}

/// A pane's title, saying so when the pane is showing only part of its
/// section. A truncated list that looks complete is worse than no list: the
/// operator concludes the earlier work never happened.
fn pane_title(name: &str, window: &Window) -> String {
    match window.note() {
        Some(note) => format!("{name}· {note} "),
        None => name.to_owned(),
    }
}

fn pane_block(title: &str, focused: bool) -> Block<'static> {
    Block::default()
        .title(title.to_owned())
        .borders(Borders::ALL)
        .border_type(BorderType::Rounded)
        .border_style(if focused {
            Style::default().fg(ACCENT)
        } else {
            Style::default().fg(MUTED)
        })
}

/// How many items to decorate for a frame. A `List` paints its rows top
/// down starting at the selected item, so nothing beyond the viewport can
/// appear; wrapping the whole session on every frame made each draw
/// O(session) when only O(viewport) can be seen. The budget is the pane's
/// rows plus one partially visible item: the wrapped head of an earlier item
/// is allowed to fill the viewport, but further items cannot paint a row.
fn visible_item_range<T>(
    items: &[T],
    selected: usize,
    line_count: impl Fn(&T) -> usize,
    visible_rows: usize,
) -> (usize, usize, usize) {
    let first = selected.min(items.len().saturating_sub(1));
    let mut budget = visible_rows + 2;
    let mut count = 0;
    for item in &items[first..] {
        if count > 0 && line_count(item) > budget {
            break;
        }
        budget = budget.saturating_sub(line_count(item));
        count += 1;
    }
    (first, count, visible_rows + 2)
}

fn chat_line_count(message: &ChatMessage, width: usize) -> usize {
    // Header line, wrapped text, a reactions row, and the separating blank.
    1 + wrap_display(&message.text, width).len()
        + usize::from(message.reactions.iter().any(|reaction| reaction.active))
        + 1
}

fn chat_item<'a>(message: &ChatMessage, content_width: usize) -> ListItem<'a> {
    let (icon, color) = match message.role.as_str() {
        "user" => ("🧑", ACCENT),
        "assistant" => ("🤖", SUCCESS),
        "system" => ("🧬", WARNING),
        "tool" => ("🔧", Color::Magenta),
        _ => ("•", Color::White),
    };
    let folded = if message.visibility == "folded" {
        " · folded"
    } else {
        ""
    };
    let reactions = message
        .reactions
        .iter()
        .filter(|reaction| reaction.active)
        .map(|reaction| reaction.emoji.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let mut lines = vec![Line::from(vec![
        Span::raw(format!("{icon} ")),
        Span::styled(
            format!("{}{}", message.author, folded),
            Style::default().fg(color).add_modifier(Modifier::BOLD),
        ),
    ])];
    lines.extend(
        wrap_display(&message.text, content_width)
            .into_iter()
            .map(Line::raw),
    );
    if !reactions.is_empty() {
        lines.push(Line::styled(
            format!("  {reactions}"),
            Style::default().fg(WARNING),
        ));
    }
    lines.push(Line::raw(""));
    ListItem::new(Text::from(lines))
}

fn render_chat(frame: &mut Frame<'_>, app: &mut App, area: Rect) {
    let content_width = area.width.saturating_sub(4).max(1) as usize;
    let visible_rows = area.height.saturating_sub(2) as usize;
    let (first, count, _) = visible_item_range(
        &app.snapshot.chat,
        app.chat_selected,
        |message| chat_line_count(message, content_width),
        visible_rows,
    );
    // `app.chat_selected` stays absolute so reactions and pending guards keep
    // addressing the full snapshot; the widget state below must not. The
    // `List` only receives this slice, and ratatui resolves both offset and
    // selection against the items it was given, clamped to their length --
    // handing it the absolute indices made it start the render partway into
    // the slice and highlight a message below the selected one whenever the
    // operator had scrolled at all. The slice starts at the selected item
    // (`visible_item_range` anchors the window there), so the relative
    // selection is its distance from `first`, clamped into the slice.
    let items: Vec<ListItem<'_>> = app.snapshot.chat[first..first + count]
        .iter()
        .map(|message| chat_item(message, content_width))
        .collect();
    let list = List::new(items)
        .block(pane_block(
            &pane_title(" Relationship ", &app.snapshot.chat_window),
            app.focus == Focus::Chat,
        ))
        .highlight_style(
            Style::default()
                .bg(Color::Rgb(30, 41, 59))
                .add_modifier(Modifier::BOLD),
        )
        .highlight_symbol("▌");
    let selected = app
        .chat_selected
        .saturating_sub(first)
        .min(count.saturating_sub(1));
    let mut state = ListState::default()
        .with_selected((!app.snapshot.chat.is_empty()).then_some(selected));
    frame.render_stateful_widget(list, area, &mut state);
}

fn category_icon(category: &str) -> &'static str {
    match category {
        "provider" => "◉",
        "tool" => "⚙",
        "work" => "◆",
        "context" => "◌",
        "cost" => "$",
        "verification" => "✓",
        "question" => "?",
        "cell" => "🧬",
        "artifact" => "▣",
        "configuration" => "≡",
        _ => "·",
    }
}

fn state_color(state: &str) -> Color {
    match state {
        "completed" | "succeeded" | "settled" | "released" | "active" => SUCCESS,
        "failed" | "cancelled" | "rejected" | "in-doubt" | "unsettled" => Color::Red,
        "waiting" | "open" | "started" | "running" | "reserved" => WARNING,
        _ => MUTED,
    }
}

fn development_line_count(entry: &DevelopmentEntry, width: usize) -> usize {
    1 + wrap_display(&entry.subject, width).len() + wrap_display(&entry.details, width).len() + 1
}

fn development_item(entry: &DevelopmentEntry, content_width: usize) -> ListItem<'static> {
    let mut lines = vec![Line::from(vec![
        Span::styled(
            format!("{:>5} ", entry.sequence),
            Style::default().fg(MUTED),
        ),
        Span::styled(
            format!(
                "{} {} · {}",
                category_icon(&entry.category),
                entry.category,
                entry.action
            ),
            Style::default().add_modifier(Modifier::BOLD),
        ),
        Span::styled(
            format!(" · {}", entry.state),
            Style::default().fg(state_color(&entry.state)),
        ),
    ])];
    lines.extend(
        wrap_display(&entry.subject, content_width)
            .into_iter()
            .map(|line| Line::styled(line, Style::default().fg(ACCENT))),
    );
    lines.extend(
        wrap_display(&entry.details, content_width)
            .into_iter()
            .map(|line| Line::styled(line, Style::default().fg(MUTED))),
    );
    lines.push(Line::raw(""));
    ListItem::new(Text::from(lines))
}

fn render_development(frame: &mut Frame<'_>, app: &mut App, area: Rect) {
    let content_width = area.width.saturating_sub(4).max(1) as usize;
    let visible_rows = area.height.saturating_sub(2) as usize;
    let (first, count, _) = visible_item_range(
        &app.snapshot.development,
        app.development_selected,
        |entry| development_line_count(entry, content_width),
        visible_rows,
    );
    let items: Vec<ListItem<'_>> = app.snapshot.development[first..first + count]
        .iter()
        .map(|entry| development_item(entry, content_width))
        .collect();
    let list = List::new(items)
        .block(pane_block(
            &pane_title(" Development ", &app.snapshot.development_window),
            app.focus == Focus::Development,
        ))
        .highlight_style(Style::default().bg(Color::Rgb(30, 41, 59)))
        .highlight_symbol("▌");
    // Slice-relative for the same reason as the relationship pane: ratatui
    // resolves the state against the items it was handed.
    let selected = app
        .development_selected
        .saturating_sub(first)
        .min(count.saturating_sub(1));
    let mut state = ListState::default()
        .with_selected((!app.snapshot.development.is_empty()).then_some(selected));
    frame.render_stateful_widget(list, area, &mut state);
}

fn pending_label(item: &PendingItem) -> String {
    let kind = match item.kind {
        PendingKind::Approval { .. } => "approval",
        PendingKind::Question { .. } => "question",
        PendingKind::InDoubt => "in-doubt effect",
        PendingKind::Unsettled => "unsettled cost",
    };
    format!("{kind}: {} · {}", item.id, item.summary)
}

fn render_pending(frame: &mut Frame<'_>, app: &mut App, area: Rect) {
    // Record what this frame actually shows. A decision key is accepted only
    // for this item, so a refresh between the painted frame and the keypress
    // cannot redirect the key onto a decision the user never read.
    app.rendered_pending = app
        .snapshot
        .pending
        .get(app.pending_selected)
        .map(|item| item.id.clone());
    let line = if let Some(item) = app.snapshot.pending.get(app.pending_selected) {
        Line::from(vec![
            Span::styled(
                format!(
                    " pending {}/{} ",
                    app.pending_selected + 1,
                    app.snapshot.pending.len()
                ),
                Style::default()
                    .fg(Color::Black)
                    .bg(WARNING)
                    .add_modifier(Modifier::BOLD),
            ),
            Span::raw(format!(" {}", pending_label(item))),
        ])
    } else {
        Line::styled(" no pending decisions ", Style::default().fg(MUTED))
    };
    let mut lines = vec![line];
    if let Some(item) = app.snapshot.pending.get(app.pending_selected) {
        let width = area.width as usize;
        for detail in item.detail.iter().take(MAXIMUM_PENDING_DETAIL) {
            lines.push(Line::styled(
                format!("   {}", truncate(detail, width.saturating_sub(3))),
                Style::default().fg(WARNING),
            ));
        }
    }
    frame.render_widget(Paragraph::new(lines), area);
}

fn render_footer(frame: &mut Frame<'_>, app: &App, area: Rect) {
    let widths = " i prompt  s steer  r react  g grant  a answer  d drive  Tab pane  ? help ";
    let available = area.width as usize;
    let keys = if widths.width() <= available {
        widths
    } else {
        " i prompt · d drive · ? help "
    };
    // An unsettled submission outranks whatever the last action reported. The
    // status line is overwritten by every refresh, so a warning that the
    // backbone may hold an input the client cannot account for has to be
    // painted from the state that persists, not from a transient message.
    //
    // Staleness ranks below an in-doubt submission and above everything else,
    // for the same reason: it disarms the decision keys, so the operator needs
    // to know it from a persistent source rather than from a status line the
    // next frame will overwrite.
    let (status, colour) = match &app.in_doubt {
        Some(submission) => (
            format!(
                "{} may already be applied — press u to settle it",
                submission.describe()
            ),
            WARNING,
        ),
        None if app.stale => (
            format!(
                "not current — decisions are disabled; press u to refresh ({})",
                app.status.replace('\n', " ")
            ),
            WARNING,
        ),
        None => (app.status.replace('\n', " "), ACCENT),
    };
    let status_width = available.saturating_sub(keys.width());
    let status = truncate(&status, status_width);
    frame.render_widget(
        Paragraph::new(Line::from(vec![
            Span::styled(keys, Style::default().fg(MUTED)),
            Span::styled(status, Style::default().fg(colour)),
        ])),
        area,
    );
}

fn render_composer(frame: &mut Frame<'_>, app: &App, area: Rect) {
    let Some(composer) = &app.composer else {
        return;
    };
    let inner_width = area.width.saturating_sub(2).max(1);
    // The cursor counts graphemes (see `Composer::cursor`), so the text
    // before it must be sliced by grapheme too, or the painted cursor lands
    // inside a combining sequence.
    let before: String = composer
        .text
        .graphemes(true)
        .take(composer.cursor)
        .collect();
    let wrapped_before = visual_position(&before, inner_width as usize);
    let block = pane_block(&composer.kind.title(), true);
    frame.render_widget(
        Paragraph::new(composer.text.as_str())
            .block(block)
            .wrap(Wrap { trim: false }),
        area,
    );
    let x = area.x + 1 + wrapped_before.0 as u16;
    let y = area.y + 1 + wrapped_before.1 as u16;
    if x < area.right().saturating_sub(1) && y < area.bottom().saturating_sub(1) {
        frame.set_cursor_position(Position::new(x, y));
    }
}

fn visual_position(text: &str, width: usize) -> (usize, usize) {
    let mut column = 0;
    let mut row = 0;
    for cluster in text.graphemes(true) {
        if cluster == "\n" {
            column = 0;
            row += 1;
            continue;
        }
        // Graphemes, not chars: a combining mark or a regional-indicator
        // pair occupies no cell beyond its base, and forcing it to width 1
        // pushes the painted cursor off the operator's actual position. The
        // width stays clamped to at least one column: a zero-width cluster
        // must not stall the cursor, and the composer treats control input
        // as printable anyway.
        let cluster_width = cluster.width().max(1);
        if column + cluster_width > width {
            column = 0;
            row += 1;
        }
        column += cluster_width;
        if column >= width {
            column = 0;
            row += 1;
        }
    }
    (column, row)
}

fn render_help(frame: &mut Frame<'_>) {
    let area = centered_rect(72, 76, frame.area());
    frame.render_widget(Clear, area);
    let help = Text::from(vec![
        Line::styled(
            "The relationship stays visible while the organism works.",
            Style::default().fg(ACCENT).add_modifier(Modifier::BOLD),
        ),
        Line::raw(""),
        Line::raw("i / p       prompt (Ctrl-T: coding/research/verification)"),
        Line::raw("s           steer active work"),
        Line::raw("r / -       add / remove reaction on selected message"),
        Line::raw("g / n       grant / deny selected approval"),
        Line::raw("a           answer selected question"),
        Line::raw("[ / ]       select pending item"),
        Line::raw("x           cancel the root scope with a reason"),
        Line::raw("d / Ctrl-R  drive / recover"),
        Line::raw("v / u       verify store / refresh and settle in-doubt input"),
        Line::raw("Tab / ← →   switch pane"),
        Line::raw("j k / ↑ ↓   move selection"),
        Line::raw("PgUp/PgDn   move by ten"),
        Line::raw("q           leave the UI (a live driver continues)"),
        Line::raw(""),
        Line::styled(
            "Composer: Enter submits · Ctrl-J newline · Esc cancels",
            Style::default().fg(WARNING),
        ),
        Line::raw(""),
        Line::styled("Press any key to close help.", Style::default().fg(MUTED)),
    ]);
    frame.render_widget(
        Paragraph::new(help)
            .block(
                Block::default()
                    .title(" nom keys ")
                    .borders(Borders::ALL)
                    .border_type(BorderType::Double)
                    .border_style(Style::default().fg(ACCENT)),
            )
            .wrap(Wrap { trim: false }),
        area,
    );
}

fn centered_rect(percent_x: u16, percent_y: u16, area: Rect) -> Rect {
    let vertical = Layout::vertical([
        Constraint::Percentage((100 - percent_y) / 2),
        Constraint::Percentage(percent_y),
        Constraint::Percentage((100 - percent_y) / 2),
    ])
    .split(area);
    Layout::horizontal([
        Constraint::Percentage((100 - percent_x) / 2),
        Constraint::Percentage(percent_x),
        Constraint::Percentage((100 - percent_x) / 2),
    ])
    .split(vertical[1])[1]
}

fn truncate(text: &str, maximum: usize) -> String {
    if text.width() <= maximum {
        return text.to_owned();
    }
    if maximum <= 1 {
        return "…".chars().take(maximum).collect();
    }
    let mut result = String::new();
    for cluster in text.graphemes(true) {
        if result.width() + cluster.width() + 1 > maximum {
            break;
        }
        result.push_str(cluster);
    }
    result.push('…');
    result
}

fn wrap_display(text: &str, maximum: usize) -> Vec<String> {
    let maximum = maximum.max(1);
    let mut result = Vec::new();
    for source_line in text.split('\n') {
        let mut line = String::new();
        let mut width = 0;
        // Wrap at grapheme boundaries: breaking between a base letter and
        // its combining mark renders the mark on its own cell, and giving
        // zero-width clusters a forced column misaligns everything after
        // them. A cluster wider than the line still goes on its own row
        // rather than being split.
        for cluster in source_line.graphemes(true) {
            let cluster_width = cluster.width();
            if width > 0 && width + cluster_width > maximum {
                result.push(line);
                line = String::new();
                width = 0;
            }
            line.push_str(cluster);
            width += cluster_width;
        }
        result.push(line);
    }
    if result.is_empty() {
        result.push(String::new());
    }
    result
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use ratatui::Terminal;
    use ratatui::backend::TestBackend;

    use super::*;
    use crate::harness::Harness;
    use crate::model::{ChatMessage, DevelopmentEntry, Reaction, Snapshot};

    #[test]
    fn cursor_position_counts_wide_characters_and_lines() {
        assert_eq!(visual_position("ab", 8), (2, 0));
        assert_eq!(visual_position("a🧬", 8), (3, 0));
        assert_eq!(visual_position("ab\nc", 8), (1, 1));
        assert_eq!(visual_position("abcd", 4), (0, 1));
    }

    #[test]
    fn truncation_obeys_display_width() {
        assert_eq!(truncate("abcdef", 4), "abc…");
        assert_eq!(truncate("🧬abc", 4), "🧬a…");
    }

    #[test]
    fn wrapping_preserves_all_text_and_unicode_width() {
        assert_eq!(wrap_display("abcdef", 3), vec!["abc", "def"]);
        assert_eq!(wrap_display("a🧬bc", 3), vec!["a🧬", "bc"]);
        assert_eq!(wrap_display("a\nb", 3), vec!["a", "b"]);
    }

    #[test]
    fn wrapping_keeps_combining_marks_attached_to_their_base() {
        // "e\u{301}" is e + combining acute: one grapheme, one column.
        // Wrapping by char either splits the mark onto its own line or
        // gives it a phantom column of its own.
        assert_eq!(wrap_display("e\u{301}b", 1), vec!["e\u{301}", "b"]);
        assert_eq!(wrap_display("abce\u{301}", 2), vec!["ab", "ce\u{301}"]);
        // A flag is one grapheme of width 2; it must never be halved.
        assert_eq!(
            wrap_display("a\u{1F1FA}\u{1F1F8}b", 2),
            vec!["a", "\u{1F1FA}\u{1F1F8}", "b"]
        );
    }

    #[test]
    fn cursor_position_counts_graphemes_not_chars() {
        // The combining acute adds no column and no line of its own.
        assert_eq!(visual_position("e\u{301}", 8), (1, 0));
        assert_eq!(visual_position("abe\u{301}", 3), (0, 1));
    }

    #[test]
    fn wrapping_a_session_is_bounded_by_the_viewport() {
        // A session of 1000 items in a 12-row pane must not wrap every
        // message: the budget is the rows the pane can paint plus one
        // partially visible item. See `visible_item_range`.
        let messages: Vec<ChatMessage> = (0..1000)
            .map(|index| ChatMessage {
                id: format!("message:{index}"),
                role: "user".to_owned(),
                author: "local".to_owned(),
                visibility: "active".to_owned(),
                text: "a long enough message that wrapping does real work".to_owned(),
                reactions: Vec::new(),
            })
            .collect();
        let width = 40;
        let (first, wrapped, budget) = visible_item_range(
            &messages,
            900,
            |message| chat_line_count(message, width),
            12,
        );
        assert_eq!(first, 900);
        // Three five-line items fill the budget; a fourth can never paint.
        assert_eq!(
            wrapped, 3,
            "budget {budget} rows allows at most three items"
        );
        assert!(
            budget <= 12 + 1 + 1,
            "budget must track the viewport, got {budget}"
        );
    }

    #[test]
    fn cost_and_blockers_are_painted() {
        let harness = Harness::new(
            PathBuf::from("unused-nom"),
            PathBuf::from("unused.sqlite3"),
            "session:test".to_owned(),
        );
        let mut app = App::new(harness, false);
        app.snapshot = Snapshot {
            budget_summary: "session-ceiling 100 reserved 10".to_owned(),
            blockers: "(blocked (approval \"approval:1\"))".to_owned(),
            ..Snapshot::default()
        };
        let backend = TestBackend::new(220, 24);
        let mut terminal = Terminal::new(backend).expect("test terminal");
        terminal
            .draw(|frame| render(frame, &mut app))
            .expect("render");
        let rendered = terminal
            .backend()
            .buffer()
            .content()
            .iter()
            .map(|cell| cell.symbol())
            .collect::<String>();
        assert!(
            rendered.contains("session-ceiling 100 reserved 10"),
            "budget summary must reach the frame"
        );
        assert!(
            rendered.contains("approval:1"),
            "blockers must reach the frame"
        );
    }

    #[test]
    fn two_pane_render_keeps_relationship_and_work_visible() {
        let harness = Harness::new(
            PathBuf::from("unused-nom"),
            PathBuf::from("unused.sqlite3"),
            "session:test".to_owned(),
        );
        let mut app = App::new(harness, false);
        app.snapshot = Snapshot {
            head: 12,
            chat: vec![ChatMessage {
                id: "message:1".to_owned(),
                role: "user".to_owned(),
                author: "local".to_owned(),
                visibility: "active".to_owned(),
                text: "Keep this prompt visible.".to_owned(),
                reactions: vec![Reaction {
                    id: "reaction:1".to_owned(),
                    emoji: "👍".to_owned(),
                    active: true,
                }],
            }],
            development: vec![DevelopmentEntry {
                sequence: 12,
                category: "provider".to_owned(),
                action: "transitioned".to_owned(),
                subject: "(provider-attempt \"provider:1\")".to_owned(),
                state: "completed".to_owned(),
                details: "((outcome success))".to_owned(),
            }],
            ..Snapshot::default()
        };
        let backend = TestBackend::new(110, 24);
        let mut terminal = Terminal::new(backend).expect("test terminal");
        terminal
            .draw(|frame| render(frame, &mut app))
            .expect("render");
        let rendered = terminal
            .backend()
            .buffer()
            .content()
            .iter()
            .map(|cell| cell.symbol())
            .collect::<String>();
        assert!(rendered.contains("Relationship"));
        assert!(rendered.contains("Development"));
        assert!(rendered.contains("Keep this prompt visible."));
        assert!(rendered.contains("provider"));
        assert!(rendered.contains("👍"));
    }

    /// The scrolled case, which the single-message test above cannot catch.
    /// ratatui resolves the list state against the items it was handed, and
    /// the panes hand it a slice starting at the selection -- so the state
    /// must be slice-relative. With absolute indices, both offset and
    /// selection clamp to the slice length: the pane started its render
    /// partway into the slice and the highlight bar sat on a message below
    /// the one the operator had selected, which is the one their next
    /// reaction or approval would actually address. Follow-to-end hid it
    /// because the final window holds one item and everything clamps to 0.
    #[test]
    fn a_scrolled_pane_highlights_the_selected_message() {
        let harness = Harness::new(
            PathBuf::from("unused-nom"),
            PathBuf::from("unused.sqlite3"),
            "session:test".to_owned(),
        );
        let mut app = App::new(harness, false);
        app.snapshot = Snapshot {
            head: 12,
            chat: (0..12)
                .map(|index| ChatMessage {
                    id: format!("message:{index}"),
                    role: "user".to_owned(),
                    author: "local".to_owned(),
                    visibility: "active".to_owned(),
                    text: format!("chat-text-{index}"),
                    reactions: Vec::new(),
                })
                .collect(),
            ..Snapshot::default()
        };
        app.chat_selected = 5;
        let backend = TestBackend::new(110, 24);
        let mut terminal = Terminal::new(backend).expect("test terminal");
        terminal
            .draw(|frame| render(frame, &mut app))
            .expect("render");
        let buffer = terminal.backend().buffer();
        let width = buffer.area.width as usize;
        let rows: Vec<String> = buffer
            .content()
            .chunks(width)
            .map(|row| row.iter().map(|cell| cell.symbol()).collect())
            .collect();
        let highlighted = rows
            .iter()
            .position(|row| row.contains("▌"))
            .expect("a highlight bar is rendered");
        // The bar sits on the selected item's header line; the line below it
        // is that item's text. The window starts at the selection, so the
        // selected message is also the first one visible.
        assert!(
            rows[highlighted + 1].contains("chat-text-5"),
            "highlight sits on {:?} instead of chat-text-5",
            rows[highlighted + 1]
        );
        let first_visible = rows
            .iter()
            .position(|row| row.contains("chat-text-"))
            .expect("some message is visible");
        assert!(
            rows[first_visible].contains("chat-text-5"),
            "window starts at {:?} instead of chat-text-5",
            rows[first_visible]
        );
    }
}
