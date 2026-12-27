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

#[derive(Default)]
pub struct QuickPanel {
    query: String,
    selected: usize,
    searching: bool,
    error: Option<String>,
    /// When GitHub may next be asked, while a search is waiting its turn.
    waiting: Option<Instant>,
    /// Goes up with every keystroke, so that an older search gives way.
    typed: u64,
}

#[derive(Clone)]
enum Hit {
    Page(Selection),
    Repo(String),
    Item(Box<WorkItem>),
}

impl Hit {
    fn url(&self) -> Option<String> {
        match self {
            Self::Page(_) => None,
            Self::Repo(name) => Some(format!("https://github.com/{name}")),
            Self::Item(item) => Some(item.url.clone()),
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

    fn quick_hits(&self) -> Vec<Hit> {
        let Some(panel) = &self.quick else {
            return Vec::new();
        };
        let query = panel.query.trim();
        let words = words(query);
        let mut pages: Vec<Selection> = vec![Selection::Overview, Selection::Inbox];
        pages.extend(PrFilter::ALL.into_iter().map(Selection::Pulls));
        pages.extend([
            Selection::Issues,
            Selection::Repositories,
            Selection::Projects,
        ]);
        let mut hits: Vec<Hit> = Vec::new();
        if query.is_empty() {
            hits.extend(pages.into_iter().map(Hit::Page));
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
        hits
    }

    pub(super) fn quick_typed(&mut self, text: String, cx: &mut Context<Self>) {
        let Some(panel) = &mut self.quick else { return };
        if panel.query == text {
            return;
        }
        panel.query = text;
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
        if query.chars().count() < 3 || self.client.is_none() || self.demo {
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
            Hit::Page(selection) => self.show(selection, cx),
            Hit::Repo(name) => self.open_repo(&name, RepoTab::Code, cx),
            Hit::Item(item) => self.open(Route::Item(item), cx),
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
            "↑↓ to choose · ↩ to open · ⌘↩ on GitHub · esc to close".to_string()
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
