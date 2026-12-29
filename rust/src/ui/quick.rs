//! ⌘K: jump to anything loaded, or search GitHub.

use super::controls::*;
use super::theme::th;
use crate::app::state::{RepoTab, Route, Selection};
use crate::app::Main;
use crate::github::SearchResults;
use crate::model::*;
use crate::quick::{score_item, score_repo, words, Reference};
use gpui_kit::component::input::Input;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::time::{Duration, Instant};

/// How long an answer from GitHub search is used again.
const REMEMBERED: Duration = Duration::from_secs(120);

/// What is looked through; Tab goes round them.
const SCOPES: [&str; 5] = ["All", "GitHub", "Files", "Go To", "Commands"];
const COMMANDS: [&str; 6] = [
    "New pull request",
    "New issue",
    "Refresh",
    "Open settings",
    "New saved search",
    "Check for updates",
];

#[derive(Default)]
pub struct QuickPanel {
    query: String,
    selected: usize,
    scope: usize,
    searching: bool,
    error: Option<String>,
    /// When GitHub may next be asked, while a search is waiting its turn.
    waiting: Option<Instant>,
    /// Goes up with every keystroke, so that an older search gives way.
    typed: u64,
}

#[derive(Clone)]
enum Hit {
    Command(usize),
    Page(Selection),
    Repo(String),
    Item(Box<WorkItem>),
    /// A file or folder of a repository browsed before.
    Path(Box<CodeLocation>),
}

impl Hit {
    fn url(&self) -> Option<String> {
        match self {
            Self::Command(_) | Self::Page(_) => None,
            Self::Repo(name) => Some(format!("https://{}/{name}", crate::github::web_host())),
            Self::Item(item) => Some(item.url.clone()),
            Self::Path(location) => Some(location.web_url()),
        }
    }
}

impl Main {
    pub(super) fn open_quick(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.quick = Some(QuickPanel::default());
        self.menu = None;
        super::set_text(&self.fields.quick, "", window, cx);
        self.fields.quick.update(cx, |f, cx| f.focus(window, cx));
        cx.notify();
    }

    fn close_quick(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.quick = None;
        self.focus.focus(window, cx);
        cx.notify();
    }

    /// What has been listed on a Code tab whose path holds all the words.
    fn browsed(&self, words: &[String]) -> Vec<Hit> {
        let mut found: Vec<(String, CodeLocation)> = Vec::new();
        for (key, listing) in &self.store.listings {
            let mut parts = key.split('\n');
            let (Some(repo), Some(branch), Some(listed)) =
                (parts.next(), parts.next(), listing.value.as_ref())
            else {
                continue;
            };
            let mut base = CodeLocation::root(self.store.repo_or_stub(repo));
            base.branch = branch.into();
            for entry in &listed.entries {
                let name = format!("{repo}/{}", entry.path);
                let lower = name.to_lowercase();
                if words.iter().all(|w| lower.contains(w.as_str())) {
                    let directory = entry.kind == EntryKind::Folder;
                    found.push((name, base.child(&entry.path, directory)));
                }
            }
        }
        found.sort_by(|a, b| (a.0.len(), &a.0).cmp(&(b.0.len(), &b.0)));
        found.dedup_by(|a, b| a.0 == b.0);
        found
            .into_iter()
            .take(30)
            .map(|f| Hit::Path(Box::new(f.1)))
            .collect()
    }

    fn quick_hits(&self) -> Vec<Hit> {
        let Some(panel) = &self.quick else {
            return Vec::new();
        };
        let mut query = panel.query.trim();
        if panel.scope == 4 || query.starts_with('>') {
            let query = query.trim_start_matches('>').trim().to_lowercase();
            return COMMANDS
                .iter()
                .enumerate()
                .filter(|(_, name)| {
                    query
                        .split_whitespace()
                        .all(|word| name.to_lowercase().contains(word))
                })
                .map(|(i, _)| Hit::Command(i))
                .collect();
        }
        let mut scope = panel.scope;
        if let Some(rest) = query.strip_prefix("file:") {
            (query, scope) = (rest.trim(), 2);
        }
        let words = words(query);
        if scope == 2 {
            return self.browsed(&words);
        }
        let mut pages: Vec<Selection> = vec![Selection::Overview, Selection::Inbox];
        pages.extend(PrFilter::ALL.into_iter().map(Selection::Pulls));
        pages.extend([
            Selection::Issues,
            Selection::Repositories,
            Selection::Projects,
        ]);
        let mut hits: Vec<Hit> = Vec::new();
        if scope == 3 {
            return pages
                .into_iter()
                .filter(|p| {
                    words
                        .iter()
                        .all(|w| p.title().to_lowercase().contains(w.as_str()))
                })
                .map(Hit::Page)
                .collect();
        }
        if query.is_empty() {
            if scope == 0 {
                hits.extend(pages.iter().cloned().map(Hit::Page));
            }
            hits.extend(
                self.store
                    .repos
                    .iter()
                    .take(8)
                    .map(|r| Hit::Repo(r.full_name.clone())),
            );
            hits.extend(
                self.store
                    .loaded_items()
                    .into_iter()
                    .take(8)
                    .map(|i| Hit::Item(Box::new(i))),
            );
            return hits;
        }
        // A pasted link or owner/name#number goes first.
        let current = match &self.location.selection {
            Selection::Repo(name) => Some(name.as_str()),
            _ => None,
        };
        let reference = Reference::parse(query, current);
        let remote = self.store.searches.get(&query.to_lowercase()).map(|s| &s.1);
        let mut items = self.store.loaded_items();
        let mut repos = self.store.repos.clone();
        if let Some(found) = remote {
            items.extend(
                found
                    .items
                    .iter()
                    .filter(|i| !self.store.loaded_items().iter().any(|l| l.id == i.id))
                    .cloned(),
            );
            repos.extend(
                found
                    .repos
                    .iter()
                    .filter(|r| !self.store.repos.iter().any(|l| l.full_name == r.full_name))
                    .cloned(),
            );
        }
        if let Some(reference) = &reference {
            let found: Vec<WorkItem> = items
                .iter()
                .filter(|i| reference.matches(i))
                .cloned()
                .collect();
            items.retain(|i| !reference.matches(i));
            hits.extend(found.into_iter().map(|i| Hit::Item(Box::new(i))));
        }
        let mut scored: Vec<(u32, Hit)> = Vec::new();
        scored.extend(
            repos
                .iter()
                .filter_map(|r| Some((score_repo(r, &words)?, Hit::Repo(r.full_name.clone())))),
        );
        scored.extend(
            items
                .iter()
                .filter_map(|i| Some((score_item(i, &words)?, Hit::Item(Box::new(i.clone()))))),
        );
        scored.sort_by_key(|s| std::cmp::Reverse(s.0));
        hits.extend(scored.into_iter().map(|s| s.1).take(40));
        // What GitHub found by a description or body that the words here don't match.
        if let Some(found) = remote {
            for item in &found.items {
                if !hits
                    .iter()
                    .any(|h| matches!(h, Hit::Item(i) if i.id == item.id))
                {
                    hits.push(Hit::Item(Box::new(item.clone())));
                }
            }
        }
        if scope == 0 {
            if !words.is_empty() {
                hits.extend(self.browsed(&words).into_iter().take(5));
            }
            hits.extend(
                pages
                    .into_iter()
                    .filter(|p| {
                        words
                            .iter()
                            .all(|w| p.title().to_lowercase().contains(w.as_str()))
                    })
                    .map(Hit::Page),
            );
        }
        hits
    }

    pub(super) fn quick_typed(&mut self, text: String, cx: &mut Context<Self>) {
        let Some(panel) = &mut self.quick else { return };
        if panel.query == text {
            return;
        }
        panel.query = text;
        self.quick_restart(cx);
    }

    /// Begins the results again, for other words or another scope.
    fn quick_restart(&mut self, cx: &mut Context<Self>) {
        let Some(panel) = &mut self.quick else { return };
        panel.selected = 0;
        panel.error = None;
        panel.searching = false;
        panel.waiting = None;
        panel.typed += 1;
        self.search_github(cx);
        cx.notify();
    }

    /// Asks GitHub once the typing has stopped, no more often than its search limit allows.
    fn search_github(&mut self, cx: &mut Context<Self>) {
        let Some(panel) = &self.quick else { return };
        let query = panel.query.trim().to_string();
        let typed = panel.typed;
        if panel.scope > 1
            || query.starts_with('>')
            || query.starts_with("file:")
            || query.chars().count() < 3
            || self.client.is_none()
            || self.demo
        {
            return;
        }
        let key = query.to_lowercase();
        if self
            .store
            .searches
            .get(&key)
            .is_some_and(|s| s.0.elapsed() < REMEMBERED)
        {
            return;
        }
        let now = Instant::now();
        let allowed = self.search_budget.next_allowed(now);
        let wait = allowed
            .saturating_duration_since(now)
            .max(Duration::from_millis(350));
        if wait > Duration::from_secs(1) {
            if let Some(panel) = &mut self.quick {
                panel.waiting = Some(now + wait);
            }
            self.count_down(typed, cx);
        }
        cx.spawn(async move |this, cx| {
            cx.background_executor().timer(wait).await;
            let _ = this.update(cx, |this, cx| {
                let Some(panel) = this.quick.as_mut().filter(|p| p.typed == typed) else {
                    return;
                };
                panel.searching = true;
                panel.waiting = None;
                this.search_budget.spend(Instant::now());
                let asked = query.clone();
                this.fetch(
                    cx,
                    move |c| match Reference::parse(&asked, None)
                        .filter(|_| asked.starts_with("https://"))
                    {
                        Some(reference) => c.resolve(&reference),
                        None => c.search_everything(&asked),
                    },
                    move |this, result: Result<SearchResults, String>, _| {
                        let current = this.quick.as_ref().is_some_and(|p| p.typed == typed);
                        match result {
                            Ok(found) => {
                                this.store
                                    .searches
                                    .retain(|_, s| s.0.elapsed() < REMEMBERED);
                                this.store.searches.insert(key, (Instant::now(), found));
                            }
                            Err(message) => {
                                // A refused search waits out GitHub's limit before the next one.
                                let limit = this.client.as_ref().and_then(|c| {
                                    c.rate_status()
                                        .limit(&[crate::rate::Resource::Search], chrono::Utc::now())
                                });
                                if let Some(limit) = limit {
                                    let left = (limit.until - chrono::Utc::now())
                                        .to_std()
                                        .unwrap_or_default();
                                    this.search_budget.block(Instant::now() + left);
                                }
                                if let Some(panel) = this.quick.as_mut().filter(|_| current) {
                                    panel.error = Some(message);
                                }
                            }
                        }
                        if let Some(panel) = this.quick.as_mut().filter(|_| current) {
                            panel.searching = false;
                        }
                    },
                );
                cx.notify();
            });
        })
        .detach();
    }

    /// Redraws the seconds left while a search waits.
    fn count_down(&mut self, typed: u64, cx: &mut Context<Self>) {
        cx.spawn(async move |this, cx| loop {
            cx.background_executor().timer(Duration::from_secs(1)).await;
            let going = this.update(cx, |this, cx| {
                cx.notify();
                this.quick
                    .as_ref()
                    .is_some_and(|p| p.typed == typed && p.waiting.is_some())
            });
            if !matches!(going, Ok(true)) {
                break;
            }
        })
        .detach();
    }

    fn take(&mut self, hit: Hit, on_github: bool, window: &mut Window, cx: &mut Context<Self>) {
        self.close_quick(window, cx);
        if on_github {
            if let Some(url) = hit.url() {
                cx.open_url(&url);
                return;
            }
        }
        match hit {
            Hit::Command(i) => match i {
                0 => self.open_new_pull_request(None, window, cx),
                1 => window.dispatch_action(Box::new(super::NewIssue), cx),
                2 => self.reload(cx),
                3 => self.settings_open = true,
                4 => self.new_search(window, cx),
                _ => window.dispatch_action(Box::new(super::CheckForUpdates), cx),
            },
            Hit::Page(selection) => self.show(selection, cx),
            Hit::Repo(name) => self.open_repo(&name, RepoTab::Code, cx),
            Hit::Item(item) => self.open(Route::Item(item), cx),
            Hit::Path(location) => self.open(Route::Code(location), cx),
        }
    }

    pub(super) fn quick_choose(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(selected) = self.quick.as_ref().map(|p| p.selected) else {
            return;
        };
        if let Some(hit) = self.quick_hits().into_iter().nth(selected) {
            let on_github = window.modifiers().platform;
            self.take(hit, on_github, window, cx);
        }
    }

    /// Whether the panel took the key.
    pub(super) fn quick_key(
        &mut self,
        key: &str,
        command: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> bool {
        match key {
            "escape" => self.close_quick(window, cx),
            "k" if command => self.close_quick(window, cx),
            "tab" => {
                let back = window.modifiers().shift;
                if let Some(panel) = &mut self.quick {
                    let step = if back { SCOPES.len() - 1 } else { 1 };
                    panel.scope = (panel.scope + step) % SCOPES.len();
                }
                self.quick_restart(cx);
            }
            "up" | "down" => {
                let count = self.quick_hits().len();
                if let Some(panel) = &mut self.quick {
                    let by: i64 = if key == "up" { -1 } else { 1 };
                    panel.selected =
                        (panel.selected as i64 + by).clamp(0, count.max(1) as i64 - 1) as usize;
                }
            }
            _ => return false,
        }
        true
    }

    pub(super) fn quick_window(
        &mut self,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<AnyElement> {
        let t = th();
        let panel = self.quick.as_ref()?;
        let (selected, searching, error) = (panel.selected, panel.searching, panel.error.clone());
        let waiting = panel
            .waiting
            .map(|w| w.saturating_duration_since(Instant::now()).as_secs() + 1);
        let chosen_scope = panel.scope;
        let scopes: Vec<(usize, &str)> = SCOPES.into_iter().enumerate().collect();
        let scopes = self.segments(
            "quick-scope",
            &scopes,
            chosen_scope,
            cx,
            |this, scope, _, cx| {
                if let Some(panel) = &mut this.quick {
                    panel.scope = scope;
                }
                this.quick_restart(cx);
            },
        );
        let hits = self.quick_hits();
        // The chosen row stays in view without a scroll position to keep.
        let first = selected.saturating_sub(9);
        let rows: Vec<AnyElement> = hits
            .into_iter()
            .enumerate()
            .skip(first)
            .take(12)
            .map(|(index, hit)| {
                let (lead, head, under) = match &hit {
                    Hit::Command(i) => (
                        icon("bolt", 14., t.text_3),
                        COMMANDS[*i].to_string(),
                        "Command".into(),
                    ),
                    Hit::Page(selection) => (
                        icon("right", 14., t.text_3),
                        selection.title(),
                        "Page".to_string(),
                    ),
                    Hit::Repo(name) => (
                        icon("repo", 14., t.text_3),
                        name.clone(),
                        self.store
                            .repo_named(name)
                            .map(|r| r.description.clone())
                            .unwrap_or_default(),
                    ),
                    Hit::Path(location) => (
                        icon(
                            if location.directory { "folder" } else { "file" },
                            14.,
                            t.text_3,
                        ),
                        location
                            .path
                            .rsplit('/')
                            .next()
                            .unwrap_or_default()
                            .to_string(),
                        format!("{} · {}", location.repo.full_name, location.path),
                    ),
                    Hit::Item(item) => (
                        item_icon(item),
                        item.title.clone(),
                        format!("{} · {}", item.reference(), item.author),
                    ),
                };
                list_row(("hit", index), lead, &head, under, index == selected)
                    .on_click(cx.listener(move |this, _, window, cx| {
                        let on_github = window.modifiers().platform;
                        this.take(hit.clone(), on_github, window, cx);
                    }))
                    .into_any_element()
            })
            .collect();
        let status = if searching {
            "Searching GitHub…".to_string()
        } else if let Some(seconds) = waiting {
            format!("GitHub search in {seconds}s")
        } else {
            "↑↓ to choose · ⇥ to change scope · ↩ to open · ⌘↩ on GitHub · esc to close".to_string()
        };
        let empty = rows.is_empty();
        Some(
            div()
                .absolute()
                .top_0()
                .left_0()
                .size_full()
                .flex()
                .flex_col()
                .items_center()
                .pt(px(90.))
                .bg(rgba(0x00000066))
                .occlude()
                .child(
                    card()
                        .w(px(620.))
                        .max_h(px(600.))
                        .overflow_hidden()
                        .shadow_lg()
                        .on_mouse_down_out(
                            cx.listener(|this, _, window, cx| this.close_quick(window, cx)),
                        )
                        .child(
                            div()
                                .p(px(10.))
                                .border_b_1()
                                .border_color(rgba(t.line))
                                .child(Input::new(&self.fields.quick)),
                        )
                        .child(div().flex().px(px(10.)).pt(px(8.)).child(scopes))
                        .children(error.map(|e| problem(&e).m(px(8.))))
                        .child(
                            div()
                                .flex()
                                .flex_col()
                                .py(px(5.))
                                .children(rows)
                                .when(empty, |d| {
                                    d.child(muted("Nothing matches.").px(px(14.)).py(px(8.)))
                                }),
                        )
                        .child(
                            faint(status)
                                .px(px(14.))
                                .py(px(8.))
                                .border_t_1()
                                .border_color(rgba(t.line)),
                        ),
                )
                .into_any_element(),
        )
    }
}
