//! The files a pull request changes: the tree, the diff itself, and commenting on its lines.

use super::controls::*;
use super::theme::th;
use crate::app::Main;
use crate::diff::{self, Line, LineKind, Row};
use crate::model::*;
use crate::syntax::{self, Token};
use gpui_kit::component::input::{Input, Textarea};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::collections::{HashMap, HashSet};
use std::ops::Range;
use std::rc::Rc;

/// Lines of one file drawn before "Show more lines".
const LINES_SHOWN: usize = 600;

/// A file's patch, taken apart once.
pub struct Prepared {
    pub(super) lines: Vec<Line>,
    split: Vec<Row>,
    pub(super) colors: HashMap<usize, Vec<(Range<usize>, Token)>>,
    pub(super) emphasis: HashMap<usize, Vec<Range<usize>>>,
}

pub(super) fn prepare(patch: &str, path: &str, ignoring_space: bool) -> Prepared {
    let mut lines = diff::parse(patch);
    if ignoring_space {
        lines = diff::ignoring_whitespace(lines);
    }
    let mut colors = HashMap::new();
    if let Some(language) = syntax::language(path) {
        // The old and new file each carry their own unclosed comment or string.
        let (mut old, mut new) = (None, None);
        for (index, line) in lines.iter().enumerate() {
            let spans = match line.kind {
                LineKind::Hunk => {
                    (old, new) = (None, None);
                    continue;
                }
                LineKind::Note => continue,
                LineKind::Deletion => syntax::scan(line.code(), &language, &mut old),
                LineKind::Addition => syntax::scan(line.code(), &language, &mut new),
                LineKind::Context => {
                    syntax::scan(line.code(), &language, &mut old);
                    syntax::scan(line.code(), &language, &mut new)
                }
            };
            if !spans.is_empty() {
                colors.insert(index, spans);
            }
        }
    }
    let split = diff::split(&lines);
    let emphasis = diff::emphasis(&lines, ignoring_space);
    Prepared {
        lines,
        split,
        colors,
        emphasis,
    }
}

#[derive(Clone, PartialEq)]
enum DiffRow {
    Header(usize),
    Notice(usize, &'static str),
    Deferred(usize, &'static str),
    /// A line of the unified diff, by its index.
    Line(usize, usize),
    /// A row of the side by side diff.
    Pair(usize, usize),
    Thread(usize, String),
    Draft(usize, usize),
    Composer(usize),
    More(usize, usize),
    Gap,
}

#[derive(PartialEq, Clone, Copy, Default)]
pub enum Tab {
    #[default]
    Conversation,
    Commits,
    Files,
}

/// What is open and typed on the pull request being looked at.
pub struct DiffPane {
    pub tab: Tab,
    /// The lines a comment is being written on.
    pub range: Option<LineRange>,
    /// The thread a reply is being written to.
    pub reply_to: Option<String>,
    pub preview: bool,
    /// The pending comment being rewritten, by its place in the draft.
    editing: Option<usize>,
    collapsed: HashSet<String>,
    loaded: HashSet<String>,
    limits: HashMap<String, usize>,
    closed_folders: HashSet<String>,
    prepared: HashMap<(String, bool), Rc<Prepared>>,
    rows: Rc<Vec<DiffRow>>,
    list: ListState,
    revision: String,
    pub item: String,
}

impl Default for DiffPane {
    fn default() -> Self {
        Self {
            tab: Tab::default(),
            range: None,
            reply_to: None,
            preview: false,
            editing: None,
            collapsed: HashSet::new(),
            loaded: HashSet::new(),
            limits: HashMap::new(),
            closed_folders: HashSet::new(),
            prepared: HashMap::new(),
            rows: Default::default(),
            list: ListState::new(0, ListAlignment::Top, px(800.)),
            revision: String::new(),
            item: String::new(),
        }
    }
}

impl DiffPane {
    /// Leaving a pull request folds away its composers.
    pub fn leave(&mut self) {
        self.range = None;
        self.reply_to = None;
        self.preview = false;
        self.editing = None;
    }

    /// A fresh read of the pull request: patches taken apart before are out of date.
    pub fn opened(&mut self, detail: &ItemDetail) {
        let revision = format!(
            "{}:{}",
            detail.item.id,
            detail.item.head_sha.as_deref().unwrap_or("")
        );
        if self.revision != revision {
            self.revision = revision;
            self.prepared.clear();
        }
    }

    fn switch_to(&mut self, item: &str) {
        *self = Self {
            item: item.into(),
            ..Self::default()
        };
    }
}

/// Code with its syntax colours, and the changed words marked behind them.
pub fn code_text(
    code: &str,
    colors: &[(Range<usize>, Token)],
    marks: &[Range<usize>],
    mark: u32,
) -> StyledText {
    let t = th();
    let mut cuts: Vec<usize> = vec![0, code.len()];
    cuts.extend(colors.iter().flat_map(|c| [c.0.start, c.0.end]));
    cuts.extend(marks.iter().flat_map(|m| [m.start, m.end]));
    cuts.retain(|c| *c <= code.len() && code.is_char_boundary(*c));
    cuts.sort_unstable();
    cuts.dedup();
    let highlights: Vec<(Range<usize>, HighlightStyle)> = cuts
        .windows(2)
        .filter_map(|w| {
            let (start, end) = (w[0], w[1]);
            let color = colors
                .iter()
                .find(|c| c.0.start <= start && end <= c.0.end)
                .map(|c| match c.1 {
                    Token::Comment => t.text_3,
                    Token::Str => t.green,
                    Token::Number => t.amber,
                    Token::Keyword => t.purple,
                    Token::Type => t.blue,
                });
            let marked = marks.iter().any(|m| m.start <= start && end <= m.end);
            (color.is_some() || marked).then(|| {
                let style = HighlightStyle {
                    color: color.map(|c| rgb(c).into()),
                    background_color: marked.then(|| rgba(mark << 8 | 0x48).into()),
                    ..HighlightStyle::default()
                };
                (start..end, style)
            })
        })
        .collect();
    StyledText::new(code.to_string()).with_highlights(highlights)
}

pub(super) fn number(n: Option<i64>) -> Div {
    div()
        .flex_none()
        .w(px(44.))
        .pr(px(8.))
        .text_right()
        .text_color(rgb(th().text_3))
        .child(n.map(|n| n.to_string()).unwrap_or_default())
}

pub(super) fn wash(kind: LineKind) -> Option<u32> {
    let t = th();
    match kind {
        LineKind::Addition => Some(t.green << 8 | 0x1a),
        LineKind::Deletion => Some(t.red << 8 | 0x1a),
        LineKind::Hunk => Some(t.blue << 8 | 0x14),
        _ => None,
    }
}

impl Main {
    fn prepared(&mut self, file: &ChangedFile) -> Option<Rc<Prepared>> {
        let patch = file.patch.as_ref()?;
        let space = self.settings.hide_whitespace;
        Some(
            self.diff
                .prepared
                .entry((file.filename.clone(), space))
                .or_insert_with(|| Rc::new(prepare(patch, &file.filename, space)))
                .clone(),
        )
    }

    /// The detail of the item on show.
    pub(super) fn shown_detail(&self) -> Option<&ItemDetail> {
        self.store.details.get(&self.diff.item)?.value.as_ref()
    }

    /// Forgets what was open and typed when another item comes on show.
    pub(super) fn follow_item(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(crate::app::state::Route::Item(item)) = self.location.top() else {
            return;
        };
        if self.diff.item != item.id {
            let id = item.id.clone();
            self.diff.switch_to(&id);
            let body = self
                .store
                .personal
                .notes
                .get(&format!("comment:{id}"))
                .map_or("", |v| v.1.as_str());
            super::set_area(&self.fields.comment, body, window, cx);
            super::set_area(&self.fields.reply, "", window, cx);
            super::set_text(&self.fields.filter_files, "", window, cx);
        }
    }

    fn drafts_of(&self, id: &str) -> &[DraftComment] {
        self.drafts
            .get(id)
            .map(|d| d.comments.as_slice())
            .unwrap_or_default()
    }

    fn build_rows(&mut self, detail: &ItemDetail, files: &[usize]) -> Vec<DiffRow> {
        let split = self.settings.split_diff;
        let id = detail.item.id.clone();
        let drafts: Vec<DraftComment> = self.drafts_of(&id).to_vec();
        let mut rows = Vec::new();
        for &index in files {
            let file = &detail.files[index];
            rows.push(DiffRow::Header(index));
            if self.diff.collapsed.contains(&file.filename) {
                rows.push(DiffRow::Gap);
                continue;
            }
            let loaded = self.diff.loaded.contains(&file.filename);
            if let (Some(reason), false) = (diff::deferral(file), loaded) {
                rows.push(DiffRow::Deferred(index, reason));
                rows.push(DiffRow::Gap);
                continue;
            }
            let Some(prepared) = self.prepared(file) else {
                rows.push(DiffRow::Notice(
                    index,
                    "No diff to show: a binary file, or one too large for GitHub.",
                ));
                rows.push(DiffRow::Gap);
                continue;
            };
            if self.settings.hide_whitespace
                && !prepared
                    .lines
                    .iter()
                    .any(|l| matches!(l.kind, LineKind::Addition | LineKind::Deletion))
            {
                rows.push(DiffRow::Notice(index, "Only whitespace changed."));
                rows.push(DiffRow::Gap);
                continue;
            }
            let threads: Vec<(Side, i64, String)> = detail
                .threads()
                .iter()
                .filter(|t| t.path == file.filename && !t.outdated)
                .filter_map(|t| Some((t.side, t.line?, t.id.clone())))
                .collect();
            let composing = self
                .diff
                .range
                .as_ref()
                .filter(|r| r.path == file.filename)
                .and_then(|r| diff::indices(r, &prepared.lines))
                .map(|r| r.1);
            let after = |line: &Line, rows: &mut Vec<DiffRow>| {
                for (side, number, thread) in &threads {
                    if line.is_at(*side, *number) {
                        rows.push(DiffRow::Thread(index, thread.clone()));
                    }
                }
                for (position, draft) in drafts.iter().enumerate() {
                    if draft.range.path == file.filename
                        && line.is_at(draft.range.side, draft.range.line)
                    {
                        rows.push(DiffRow::Draft(index, position));
                    }
                }
            };
            let total = if split {
                prepared.split.len()
            } else {
                prepared.lines.len()
            };
            let limit = self
                .diff
                .limits
                .get(&file.filename)
                .copied()
                .unwrap_or(LINES_SHOWN);
            for position in 0..total.min(limit) {
                let involved: Vec<usize> = if split {
                    rows.push(DiffRow::Pair(index, position));
                    match prepared.split[position] {
                        Row::Full(line) => vec![line],
                        // A context line is on both sides, and is followed once.
                        Row::Pair(left, right) if left == right => left.into_iter().collect(),
                        Row::Pair(left, right) => left.into_iter().chain(right).collect(),
                    }
                } else {
                    rows.push(DiffRow::Line(index, position));
                    vec![position]
                };
                for line in &involved {
                    after(&prepared.lines[*line], &mut rows);
                }
                if composing.is_some_and(|c| involved.contains(&c)) {
                    rows.push(DiffRow::Composer(index));
                }
            }
            if total > limit {
                rows.push(DiffRow::More(index, total - limit));
            }
            rows.push(DiffRow::Gap);
        }
        rows
    }

    /// Starts a comment on a line, or with ⇧ grows the one being written to take it in.
    fn comment_on(&mut self, file: usize, line: usize, extend: bool) {
        let Some(path) = self
            .shown_detail()
            .and_then(|d| d.files.get(file))
            .map(|f| f.filename.clone())
        else {
            return;
        };
        let Some(prepared) = self
            .diff
            .prepared
            .get(&(path.clone(), self.settings.hide_whitespace))
            .cloned()
        else {
            return;
        };
        let grown = self
            .diff
            .range
            .as_ref()
            .filter(|r| extend && r.path == path)
            .and_then(|r| diff::extended(r, line, &prepared.lines));
        self.diff.range = grown.or_else(|| {
            let (side, number) = prepared.lines.get(line)?.anchor()?;
            Some(LineRange {
                path,
                side,
                line: number,
                start_side: None,
                start_line: None,
            })
        });
        self.diff.reply_to = None;
        self.diff.editing = None;
    }

    /// Scrolls to the next file after the one at the top that isn't viewed, going round once.
    pub(super) fn next_unviewed(&mut self) {
        let Some(detail) = self.shown_detail() else {
            return;
        };
        let Some(viewed) = &detail.viewed else { return };
        let unviewed: Vec<bool> = detail
            .files
            .iter()
            .map(|f| viewed.get(&f.filename).is_none_or(|v| v != "VIEWED"))
            .collect();
        let names: Vec<String> = detail.files.iter().map(|f| f.filename.clone()).collect();
        let found = self
            .next_row(|row| matches!(row, DiffRow::Header(f) if unviewed.get(*f) == Some(&true)));
        if let Some((at, DiffRow::Header(file))) = found {
            // It may have been folded by hand; what is jumped to is opened.
            self.diff.collapsed.remove(&names[file]);
            self.scroll_diff(at);
        }
    }

    pub(super) fn next_unresolved(&mut self) {
        let Some(detail) = self.shown_detail() else {
            return;
        };
        let open: HashSet<String> = detail
            .threads()
            .iter()
            .filter(|t| !t.resolved)
            .map(|t| t.id.clone())
            .collect();
        let found = self.next_row(|row| matches!(row, DiffRow::Thread(_, id) if open.contains(id)));
        if let Some((at, _)) = found {
            self.scroll_diff(at);
        }
    }

    fn next_row(&self, wanted: impl Fn(&DiffRow) -> bool) -> Option<(usize, DiffRow)> {
        let rows = &self.diff.rows;
        let top = self.diff.list.logical_scroll_top().item_ix;
        (top + 1..rows.len())
            .chain(0..=top.min(rows.len().checked_sub(1)?))
            .find(|&i| wanted(&rows[i]))
            .map(|i| (i, rows[i].clone()))
    }

    fn scroll_diff(&mut self, at: usize) {
        self.diff.list.scroll_to(ListOffset {
            item_ix: at,
            offset_in_item: px(0.),
        });
    }

    /// Keeps what is in the composer until the review is submitted.
    pub(super) fn keep_comment(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let body = self.fields.reply.read(cx).value().trim().to_string();
        let (Some(range), false) = (self.diff.range.clone(), body.is_empty()) else {
            return;
        };
        self.diff.range = None;
        let editing = self.diff.editing.take();
        let commit = self.shown_detail().and_then(|d| d.item.head_sha.clone());
        let draft = self.drafts.entry(self.diff.item.clone()).or_default();
        draft.commit = draft.commit.clone().or(commit);
        match editing.and_then(|at| draft.comments.get_mut(at)) {
            Some(comment) => comment.body = body,
            None => draft.comments.push(DraftComment { range, body }),
        }
        self.save_drafts();
        super::set_area(&self.fields.reply, "", window, cx);
    }

    fn half(
        &mut self,
        file: usize,
        line: Option<usize>,
        prepared: &Prepared,
        left: bool,
        can_comment: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let base = div().flex().flex_1().min_w_0().items_start();
        let Some(index) = line else {
            return base.bg(rgba(t.raise)).into_any_element();
        };
        let line = &prepared.lines[index];
        let shown = if left { line.old } else { line.new };
        let selected = self.selected_line(file, line);
        let gutter = self
            .pressable(
                ("gutter", (index * 2 + left as usize) | (file << 24)),
                cx,
                move |this, window, cx| {
                    if can_comment {
                        this.comment_on(file, index, window.modifiers().shift);
                        cx.notify();
                    }
                },
            )
            .child(number(shown));
        base.when_some(wash(line.kind), |d, color| d.bg(rgba(color)))
            .when(selected, |d| d.bg(rgba(t.amber << 8 | 0x2c)))
            .child(gutter)
            .child(
                div().flex_1().min_w_0().pr(px(6.)).child(code_text(
                    line.code(),
                    prepared
                        .colors
                        .get(&index)
                        .map(Vec::as_slice)
                        .unwrap_or_default(),
                    prepared
                        .emphasis
                        .get(&index)
                        .map(Vec::as_slice)
                        .unwrap_or_default(),
                    if line.kind == LineKind::Deletion {
                        t.red
                    } else {
                        t.green
                    },
                )),
            )
            .into_any_element()
    }

    fn selected_line(&self, file: usize, line: &Line) -> bool {
        let Some(range) = &self.diff.range else {
            return false;
        };
        if self
            .shown_detail()
            .and_then(|d| d.files.get(file))
            .map(|f| &f.filename)
            != Some(&range.path)
        {
            return false;
        }
        let Some((side, number)) = line.anchor() else {
            return false;
        };
        let start = range.start_line.unwrap_or(range.line);
        side == range.side && (start.min(range.line)..=start.max(range.line)).contains(&number)
    }

    fn diff_row(
        &mut self,
        position: usize,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let Some(row) = self.diff.rows.get(position).cloned() else {
            return div().into_any_element();
        };
        let id = self.diff.item.clone();
        let Some(detail) = self.shown_detail() else {
            return div().into_any_element();
        };
        let can_comment = detail.item.head_sha.is_some();
        let framed = |d: Div| {
            d.w_full()
                .bg(rgb(t.card))
                .border_l_1()
                .border_r_1()
                .border_color(rgba(t.line))
        };
        match row {
            DiffRow::Gap => div().h(px(12.)).into_any_element(),
            DiffRow::Header(index) => {
                let Some(file) = detail.files.get(index).cloned() else {
                    return div().into_any_element();
                };
                let viewed = detail
                    .viewed
                    .as_ref()
                    .and_then(|v| v.get(&file.filename))
                    .cloned();
                let trackable = detail.viewed.is_some();
                let folded = self.diff.collapsed.contains(&file.filename);
                let name = file.filename.clone();
                let fold = self.button(
                    ("fold", index),
                    Btn::square(if folded { "right" } else { "chevron" }, "Fold"),
                    cx,
                    move |this, _, _| {
                        if !this.diff.collapsed.remove(&name) {
                            this.diff.collapsed.insert(name.clone());
                        }
                    },
                );
                let path = file.filename.clone();
                let ticked = viewed.as_deref() == Some("VIEWED");
                let tick = trackable.then(|| {
                    let label = if ticked { "Viewed" } else { "Mark viewed" };
                    let button = Btn::new(label).on(ticked);
                    let button = if ticked { button.icon("check") } else { button };
                    self.button(("viewed", index), button, cx, move |this, _, cx| {
                        let id = this.diff.item.clone();
                        this.set_viewed(&id, &path, !ticked, cx);
                        // A file that is done with folds away, as on GitHub.
                        if ticked {
                            this.diff.collapsed.remove(&path);
                        } else {
                            this.diff.collapsed.insert(path.clone());
                        }
                    })
                });
                let copied = file.filename.clone();
                let copy = self.button(
                    ("copy-path", index),
                    Btn::square("copy", "Copy path"),
                    cx,
                    move |this, _, cx| {
                        cx.write_to_clipboard(ClipboardItem::new_string(copied.clone()));
                        this.toast("Path copied.", cx);
                    },
                );
                let renamed = file.previous_filename.as_ref().map(|p| format!("{p} → "));
                framed(div())
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .px(px(8.))
                    .py(px(5.))
                    .border_t_1()
                    .rounded_t(px(9.))
                    .bg(rgba(t.raise_2))
                    .child(fold)
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .truncate()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(format!("{}{}", renamed.unwrap_or_default(), file.filename)),
                    )
                    .when(viewed.as_deref() == Some("DISMISSED"), |d| {
                        d.child(chip("Changed since viewed", Some(t.amber)))
                    })
                    .child(
                        div()
                            .flex_none()
                            .text_color(rgb(t.green))
                            .child(format!("+{}", file.additions)),
                    )
                    .child(
                        div()
                            .flex_none()
                            .text_color(rgb(t.red))
                            .child(format!("−{}", file.deletions)),
                    )
                    .child(copy)
                    .children(tick)
                    .into_any_element()
            }
            DiffRow::Notice(_, text) => framed(div())
                .p(px(12.))
                .child(muted(text))
                .into_any_element(),
            DiffRow::Deferred(index, reason) => {
                let name = detail
                    .files
                    .get(index)
                    .map(|f| f.filename.clone())
                    .unwrap_or_default();
                let load = self.button(
                    ("load-diff", index),
                    Btn::new("Load Diff"),
                    cx,
                    move |this, _, _| {
                        this.diff.loaded.insert(name.clone());
                    },
                );
                framed(div())
                    .flex()
                    .items_center()
                    .gap(px(10.))
                    .p(px(12.))
                    .child(muted(reason))
                    .child(load)
                    .into_any_element()
            }
            DiffRow::More(index, left) => {
                let name = detail
                    .files
                    .get(index)
                    .map(|f| f.filename.clone())
                    .unwrap_or_default();
                let more = self.button(
                    ("more-lines", index),
                    Btn::new("Show more lines"),
                    cx,
                    move |this, _, _| {
                        *this.diff.limits.entry(name.clone()).or_insert(LINES_SHOWN) += LINES_SHOWN;
                    },
                );
                framed(div())
                    .flex()
                    .items_center()
                    .gap(px(10.))
                    .p(px(10.))
                    .child(more)
                    .child(faint(format!("{left} more")))
                    .into_any_element()
            }
            DiffRow::Line(index, line_index) => {
                let Some(file) = detail.files.get(index).cloned() else {
                    return div().into_any_element();
                };
                let Some(prepared) = self.prepared(&file) else {
                    return div().into_any_element();
                };
                let Some(line) = prepared.lines.get(line_index) else {
                    return div().into_any_element();
                };
                let selected = self.selected_line(index, line);
                let plain = matches!(line.kind, LineKind::Hunk | LineKind::Note);
                let sign = match line.kind {
                    LineKind::Addition => "+",
                    LineKind::Deletion => "−",
                    _ => "",
                };
                let gutter = self
                    .pressable(
                        ("line", line_index | (index << 24)),
                        cx,
                        move |this, window, cx| {
                            if can_comment {
                                this.comment_on(index, line_index, window.modifiers().shift);
                                cx.notify();
                            }
                        },
                    )
                    .flex()
                    .flex_none()
                    .child(number(line.old))
                    .child(number(line.new));
                framed(div())
                    .flex()
                    .items_start()
                    .font_family("Menlo")
                    .text_size(px(11.5))
                    .line_height(px(18.))
                    .when_some(wash(line.kind), |d, color| d.bg(rgba(color)))
                    .when(selected, |d| d.bg(rgba(t.amber << 8 | 0x2c)))
                    .child(gutter)
                    .child(
                        div()
                            .flex_none()
                            .w(px(14.))
                            .text_color(rgb(t.text_3))
                            .child(sign),
                    )
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .pr(px(8.))
                            .when(plain, |d| d.text_color(rgb(t.text_3)))
                            .child(code_text(
                                line.code(),
                                prepared
                                    .colors
                                    .get(&line_index)
                                    .map(Vec::as_slice)
                                    .unwrap_or_default(),
                                prepared
                                    .emphasis
                                    .get(&line_index)
                                    .map(Vec::as_slice)
                                    .unwrap_or_default(),
                                if line.kind == LineKind::Deletion {
                                    t.red
                                } else {
                                    t.green
                                },
                            )),
                    )
                    .into_any_element()
            }
            DiffRow::Pair(index, at) => {
                let Some(file) = detail.files.get(index).cloned() else {
                    return div().into_any_element();
                };
                let Some(prepared) = self.prepared(&file) else {
                    return div().into_any_element();
                };
                let base = framed(div())
                    .flex()
                    .font_family("Menlo")
                    .text_size(px(11.5))
                    .line_height(px(18.));
                match prepared.split.get(at) {
                    Some(&Row::Full(line)) => base
                        .px(px(8.))
                        .text_color(rgb(t.text_3))
                        .when_some(wash(prepared.lines[line].kind), |d, color| {
                            d.bg(rgba(color))
                        })
                        .child(prepared.lines[line].text.clone())
                        .into_any_element(),
                    Some(&Row::Pair(left, right)) => {
                        let old = self.half(index, left, &prepared, true, can_comment, cx);
                        let new = self.half(index, right, &prepared, false, can_comment, cx);
                        base.child(old)
                            .child(div().w(px(1.)).bg(rgba(t.line)))
                            .child(new)
                            .into_any_element()
                    }
                    None => base.into_any_element(),
                }
            }
            DiffRow::Thread(_, thread) => {
                let found = detail
                    .threads()
                    .into_iter()
                    .find(|t| t.id == thread)
                    .cloned();
                match found {
                    Some(thread) => framed(div())
                        .p(px(8.))
                        .child(self.thread_card(&thread, false, window, cx))
                        .into_any_element(),
                    None => div().into_any_element(),
                }
            }
            DiffRow::Draft(_, position) => {
                let Some(draft) = self.drafts_of(&id).get(position).cloned() else {
                    return div().into_any_element();
                };
                let remove = self.button(
                    ("drop-draft", position),
                    Btn::square("trash", "Discard this comment"),
                    cx,
                    move |this, _, _| {
                        let id = this.diff.item.clone();
                        if let Some(found) = this.drafts.get_mut(&id) {
                            if position < found.comments.len() {
                                found.comments.remove(position);
                            }
                        }
                        this.drafts.retain(|_, d| !d.comments.is_empty());
                        this.diff.editing = None;
                        this.diff.range = None;
                        this.save_drafts();
                    },
                );
                let edited = draft.clone();
                let edit = self.button(
                    ("edit-draft", position),
                    Btn::new("Edit"),
                    cx,
                    move |this, window, cx| {
                        this.diff.range = Some(edited.range.clone());
                        this.diff.editing = Some(position);
                        this.diff.reply_to = None;
                        super::set_area(&this.fields.reply, &edited.body, window, cx);
                    },
                );
                framed(div())
                    .p(px(8.))
                    .child(
                        panel()
                            .p(px(10.))
                            .child(
                                div()
                                    .flex()
                                    .items_center()
                                    .gap(px(8.))
                                    .child(chip("Pending", Some(t.amber)))
                                    .child(faint(draft.range.label()))
                                    .child(div().flex_1())
                                    .child(edit)
                                    .child(remove),
                            )
                            .child(draft.body.clone()),
                    )
                    .into_any_element()
            }
            DiffRow::Composer(_) => framed(div())
                .p(px(8.))
                .child(self.line_composer(cx))
                .into_any_element(),
        }
    }

    fn line_composer(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let Some(range) = self.diff.range.clone() else {
            return div().into_any_element();
        };
        let pending = self.drafts_of(&self.diff.item).len();
        let cancel = self.button("line-cancel", Btn::new("Cancel"), cx, |this, window, cx| {
            this.diff.range = None;
            this.diff.editing = None;
            super::set_area(&this.fields.reply, "", window, cx);
        });
        let add = self.button(
            "line-add",
            Btn::new(if self.diff.editing.is_some() {
                "Save"
            } else if pending > 0 {
                "Add to review"
            } else {
                "Start a review"
            }),
            cx,
            |this, window, cx| this.keep_comment(window, cx),
        );
        let post = self.button(
            "line-post",
            Btn::new("Comment now").primary().busy(self.writing),
            cx,
            |this, window, cx| {
                let body = this.fields.reply.read(cx).value().trim().to_string();
                let (Some(range), Some(item), false) = (
                    this.diff.range.clone(),
                    this.shown_detail().map(|d| d.item.clone()),
                    body.is_empty(),
                ) else {
                    return;
                };
                let id = item.id.clone();
                let handle = window.window_handle();
                this.write(
                    cx,
                    "Comment posted.",
                    move |c| c.post_line_comment(&item, &range, &body),
                    move |this, cx| {
                        this.diff.range = None;
                        let field = this.fields.reply.clone();
                        cx.defer(move |cx| {
                            let _ = handle.update(cx, |_, window, cx| {
                                super::set_area(&field, "", window, cx)
                            });
                        });
                        this.load_detail(&id, true, cx);
                    },
                );
            },
        );
        panel()
            .p(px(10.))
            .font_family("Inter")
            .child(faint(format!(
                "Commenting on {} · ⇧-click another line number to take in more",
                range.label().to_lowercase()
            )))
            .child(Textarea::new(&self.fields.reply).h(px(90.)))
            .child(
                div()
                    .flex()
                    .justify_end()
                    .gap(px(8.))
                    .child(cancel)
                    .child(add)
                    .children(self.diff.editing.is_none().then_some(post)),
            )
            .into_any_element()
    }

    fn file_tree(
        &mut self,
        detail: &ItemDetail,
        shown: &[usize],
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let files: Vec<ChangedFile> = shown
            .iter()
            .map(|&i| ChangedFile {
                filename: detail.files[i].filename.clone(),
                ..ChangedFile::default()
            })
            .collect();
        let rows: Vec<AnyElement> = diff::tree(&files, &self.diff.closed_folders)
            .into_iter()
            .enumerate()
            .map(|(index, row)| {
                let file = row.file.map(|f| shown[f]);
                let viewed = file
                    .and_then(|f| detail.viewed.as_ref()?.get(&detail.files[f].filename))
                    .is_some_and(|v| v == "VIEWED");
                let comments = file.map_or(0, |f| {
                    detail
                        .threads()
                        .iter()
                        .filter(|t| t.path == detail.files[f].filename)
                        .count()
                });
                let folded = self.diff.closed_folders.contains(&row.path);
                let path = row.path.clone();
                self.pressable(("tree", index), cx, move |this, _, _| match file {
                    Some(file) => {
                        if let Some(at) = this
                            .diff
                            .rows
                            .iter()
                            .position(|r| *r == DiffRow::Header(file))
                        {
                            this.diff.list.scroll_to(ListOffset {
                                item_ix: at,
                                offset_in_item: px(0.),
                            });
                        }
                    }
                    None => {
                        if !this.diff.closed_folders.remove(&path) {
                            this.diff.closed_folders.insert(path.clone());
                        }
                    }
                })
                .flex()
                .flex_none()
                .items_center()
                .gap(px(6.))
                .h(px(26.))
                .pl(px(8. + row.depth as f32 * 12.))
                .pr(px(8.))
                .rounded(px(6.))
                .hover(|d| d.bg(rgba(t.raise_2)))
                .child(icon(
                    match (file, folded) {
                        (Some(_), _) if viewed => "check",
                        (Some(_), _) => "file",
                        (None, true) => "right",
                        (None, false) => "chevron",
                    },
                    12.,
                    if viewed { t.green } else { t.text_3 },
                ))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .truncate()
                        .text_size(px(12.))
                        .child(row.name),
                )
                .when(comments > 0, |d| {
                    d.child(icon("comment", 10., t.text_3))
                        .child(faint(comments.to_string()))
                })
                .into_any_element()
            })
            .collect();
        div()
            .flex()
            .flex_col()
            .flex_none()
            .w(px(230.))
            .min_h_0()
            .gap(px(6.))
            .child(Input::new(&self.fields.filter_files))
            .child(
                div()
                    .id("tree")
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .children(rows),
            )
            .into_any_element()
    }

    pub(super) fn files_tab(
        &mut self,
        detail: &ItemDetail,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let filter = self.fields.filter_files.read(cx).value().to_lowercase();
        let shown: Vec<usize> = (0..detail.files.len())
            .filter(|&i| detail.files[i].filename.to_lowercase().contains(&filter))
            .collect();
        let rows = self.build_rows(detail, &shown);
        // Only the part that differs is measured again, so that the diff keeps its place.
        let old = self.diff.rows.clone();
        let head = old.iter().zip(&rows).take_while(|(a, b)| a == b).count();
        let tail = old[head..]
            .iter()
            .rev()
            .zip(rows[head..].iter().rev())
            .take_while(|(a, b)| a == b)
            .count();
        let changed = head..old.len() - tail;
        if !changed.is_empty() || rows.len() != old.len() {
            self.diff.list.splice(changed, rows.len() - head - tail);
        }
        self.diff.rows = Rc::new(rows);

        let style = self.segments(
            "diff-style",
            &[(false, "Unified"), (true, "Side by Side")],
            self.settings.split_diff,
            cx,
            |this, split, _, _| {
                this.settings.split_diff = split;
                this.save_settings();
            },
        );
        let space = self.button(
            "space",
            Btn::new("Hide Whitespace").on(self.settings.hide_whitespace),
            cx,
            |this, _, _| {
                this.settings.hide_whitespace = !this.settings.hide_whitespace;
                this.diff.list.reset(0);
                this.diff.rows = Default::default();
                this.save_settings();
            },
        );
        let viewed = detail.viewed.as_ref().map(|v| {
            let done = detail
                .files
                .iter()
                .filter(|f| v.get(&f.filename).is_some_and(|s| s == "VIEWED"))
                .count();
            faint(format!("{done} of {} viewed", detail.files.len()))
        });
        let unloaded = (detail.total_files - detail.files.len() as i64).max(0);
        let more = (unloaded > 0).then(|| {
            let id = detail.item.id.clone();
            let can = detail.can_load_more_files;
            let text = if can {
                "Load more files"
            } else {
                "GitHub lists no more files"
            };
            let button = self.button(
                "more-files",
                Btn::new(text).enabled(can),
                cx,
                move |this, _, cx| {
                    this.load_deeper(
                        &id,
                        |d| d.file_pages = (d.file_pages + 3).min(MAX_FILE_PAGES),
                        cx,
                    );
                },
            );
            div()
                .flex()
                .items_center()
                .gap(px(8.))
                .child(faint(format!("{unloaded} files not loaded")))
                .child(button)
        });
        let hidden = self.settings.hide_tree;
        let tree = (!hidden && (window.viewport_size().width > px(1180.) || self.expanded))
            .then(|| self.file_tree(detail, &shown, cx));
        let toggle = self.button(
            "tree-toggle",
            Btn::square("folder", "Show the file tree").on(!hidden),
            cx,
            move |this, _, _| {
                this.settings.hide_tree = !hidden;
                this.save_settings();
            },
        );
        let unviewed = self.button(
            "next-unviewed",
            Btn::square("file", "Next unviewed file (⌥⌘F)").enabled(detail.viewed.is_some()),
            cx,
            |this, _, _| this.next_unviewed(),
        );
        let thread = self.button(
            "next-thread",
            Btn::square("comment", "Next unresolved thread (⌥⌘T)")
                .enabled(detail.threads().iter().any(|t| !t.resolved)),
            cx,
            |this, _, _| this.next_unresolved(),
        );
        let diff = if detail.files.is_empty() {
            muted("No changed files.").into_any_element()
        } else {
            list(self.diff.list.clone(), cx.processor(Self::diff_row))
                .flex_1()
                .min_h_0()
                .into_any_element()
        };
        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .gap(px(8.))
            .px(px(14.))
            .pt(px(10.))
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.))
                    .child(toggle)
                    .child(unviewed)
                    .child(thread)
                    .child(style)
                    .child(space)
                    .children(viewed)
                    .children(more),
            )
            .child(
                div()
                    .flex()
                    .flex_1()
                    .min_h_0()
                    .gap(px(10.))
                    .children(tree)
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .flex_1()
                            .min_w_0()
                            .min_h_0()
                            .child(diff),
                    ),
            )
            .into_any_element()
    }
}
