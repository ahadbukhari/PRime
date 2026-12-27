//! The window: the bar along the top, the sidebar, the list and what was picked from it.

mod controls;
mod conversation;
mod detail;
mod diffview;
mod lists;
mod menubar;
mod pages;
mod quick;
mod repo;
mod setup;
mod sheets;
mod theme;

pub use diffview::DiffPane;
pub use quick::QuickPanel;
pub use sheets::Sheet;

use crate::app::state::{Area, Route, RunFilter, Selection};
use crate::app::Main;
use crate::model::*;
use controls::*;
use gpui_kit::component::input::{InputEvent, InputState, TextareaState};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::borrow::Cow;
use std::time::Duration;
use theme::th;

const FONTS: [&[u8]; 5] = [
    include_bytes!("../../assets/fonts/Inter-Regular.ttf"),
    include_bytes!("../../assets/fonts/Inter-Medium.ttf"),
    include_bytes!("../../assets/fonts/Inter-SemiBold.ttf"),
    include_bytes!("../../assets/fonts/Inter-Bold.ttf"),
    include_bytes!("../../assets/fonts/InterDisplay-SemiBold.ttf"),
];

actions!(
    prime,
    [
        Quit,
        CheckForUpdates,
        Minimize,
        CloseWindow,
        QuickOpen,
        Refresh,
        Back,
        Forward,
        NewPullRequest,
        NewIssue,
        OpenSettings
    ]
);

/// The text fields that stay between pictures.
pub struct Fields {
    pub search: Entity<InputState>,
    pub token: Entity<InputState>,
    /// The comment under a conversation.
    pub comment: Entity<TextareaState>,
    /// A reply to a thread, or a comment on lines of a diff.
    pub reply: Entity<TextareaState>,
    pub quick: Entity<InputState>,
    pub filter_files: Entity<InputState>,
    /// The sidebar's repository filter.
    pub filter_repos: Entity<InputState>,
    /// The filters of a repository's Pull Requests and Issues tabs.
    pub author: Entity<InputState>,
    pub assignee: Entity<InputState>,
    pub label: Entity<InputState>,
}

impl Fields {
    pub fn new(window: &mut Window, cx: &mut Context<Main>) -> Self {
        let line = |hint: &'static str, window: &mut Window, cx: &mut Context<Main>| {
            cx.new(|cx| InputState::new(window, cx).placeholder(hint))
        };
        Self {
            search: line("Search (⌘F)", window, cx),
            token: cx.new(|cx| {
                InputState::new(window, cx)
                    .placeholder("ghp_…")
                    .masked(true)
            }),
            comment: cx
                .new(|cx| TextareaState::new(window, cx).placeholder("Leave a comment (Markdown)")),
            reply: cx.new(|cx| TextareaState::new(window, cx).placeholder("Write a comment")),
            quick: line("Jump to a repository, pull request or issue…", window, cx),
            filter_files: line("Filter files", window, cx),
            filter_repos: line("Filter repositories", window, cx),
            author: line("Author", window, cx),
            assignee: line("Assignee", window, cx),
            label: line("Label", window, cx),
        }
    }
}

pub fn set_text(field: &Entity<InputState>, value: &str, window: &mut Window, cx: &mut App) {
    let value = value.to_string();
    field.update(cx, |f, cx| f.set_value(value, window, cx));
}

pub fn set_area(field: &Entity<TextareaState>, value: &str, window: &mut Window, cx: &mut App) {
    let value = value.to_string();
    field.update(cx, |f, cx| f.set_value(value, window, cx));
}

impl Main {
    pub fn subscribe(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        for field in [
            &self.fields.search,
            &self.fields.filter_files,
            &self.fields.filter_repos,
        ] {
            cx.subscribe_in(field, window, |_, _, event, _, cx| {
                if matches!(event, InputEvent::Change) {
                    cx.notify();
                }
            })
            .detach();
        }
        cx.subscribe_in(&self.fields.token, window, |this, state, event, _, cx| {
            if matches!(event, InputEvent::PressEnter { .. }) {
                let token = state.read(cx).value().to_string();
                this.connect_token(&token, cx);
                cx.notify();
            }
        })
        .detach();
        cx.subscribe_in(
            &self.fields.quick,
            window,
            |this, state, event, window, cx| match event {
                InputEvent::Change => {
                    let text = state.read(cx).value().to_string();
                    this.quick_typed(text, cx);
                }
                InputEvent::PressEnter { .. } => this.quick_choose(window, cx),
                _ => {}
            },
        )
        .detach();
        cx.observe_window_appearance(window, |this, window, cx| {
            theme::follow(this.settings.appearance, window, cx);
            cx.notify();
        })
        .detach();

        // Acts on what was pressed in the menu bar or a notification, and keeps the counts in step.
        cx.spawn_in(window, async move |this, cx| {
            let mut bar = None;
            let mut shown = None;
            let mut panel: Option<AnyWindowHandle> = None;
            let (opening, panels) = std::sync::mpsc::channel();
            loop {
                cx.background_executor()
                    .timer(Duration::from_millis(100))
                    .await;
                let alive = this.update_in(cx, |this, window, cx| {
                    while let Ok(window) = panels.try_recv() {
                        panel = window;
                    }
                    for press in crate::mac::pressed() {
                        match press {
                            crate::mac::Press::Panel(left, width) => {
                                let scale = f64::from(window.scale_factor());
                                let at = ((left / scale) as f32, (width / scale) as f32);
                                let main = cx.entity();
                                let main_window = window.window_handle();
                                let open = panel.take();
                                let opened = opening.clone();
                                // The panel reads this view, so it is made once this is done.
                                cx.defer(move |cx| {
                                    let closed = open.is_some_and(|p| {
                                        p.update(cx, |_, w, _| w.remove_window()).is_ok()
                                    });
                                    if !closed {
                                        let made = menubar::open(main, main_window, at, cx);
                                        cx.spawn(async move |_| {
                                            let window = made.await;
                                            let _ = opened.send(window);
                                        })
                                        .detach();
                                    }
                                });
                            }
                            crate::mac::Press::Open(url) => {
                                cx.activate(true);
                                window.activate_window();
                                this.open_address(&url, cx);
                            }
                        }
                    }
                    if bar.is_none() {
                        bar = crate::mac::MenuBar::new();
                    }
                    let title = menubar::status_title(this);
                    if let (Some(bar), true) = (&bar, shown.as_ref() != Some(&title)) {
                        bar.update(&title);
                        shown = Some(title);
                    }
                });
                if alive.is_err() {
                    break;
                }
            }
        })
        .detach();
    }

    /// Shows what a github.com address points at, here if it is loaded or can be read.
    pub fn open_address(&mut self, url: &str, cx: &mut Context<Self>) {
        let Some(reference) = crate::quick::Reference::parse(url, None).filter(|_| self.signed_in)
        else {
            cx.open_url(url);
            return;
        };
        let (Some(number), Some(kind)) = (reference.number, reference.kind) else {
            cx.open_url(url);
            return;
        };
        let repo = reference.repo();
        if let Some(item) = self
            .store
            .loaded_items()
            .into_iter()
            .find(|i| reference.matches(i))
        {
            return self.open(Route::Item(Box::new(item)), cx);
        }
        let fallback = url.to_string();
        self.fetch(
            cx,
            move |c| c.item(kind, number, &repo),
            move |this, result, cx| match result {
                Ok(item) => this.open(Route::Item(Box::new(item)), cx),
                Err(_) => cx.open_url(&fallback),
            },
        );
    }

    fn key(&mut self, event: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let key = event.keystroke.key.as_str();
        let command = event.keystroke.modifiers.platform;
        if self.quick.is_some() {
            if self.quick_key(key, command, window, cx) {
                cx.stop_propagation();
                cx.notify();
            }
            return;
        }
        let option = event.keystroke.modifiers.alt;
        if command && option && self.diff.tab == diffview::Tab::Files {
            match key {
                "f" => self.next_unviewed(),
                "t" => self.next_unresolved(),
                _ => return,
            }
            cx.stop_propagation();
            cx.notify();
            return;
        }
        // ⌘↩ sends what is being written on lines of a diff.
        if command && key == "enter" && self.diff.range.is_some() && self.sheet.is_none() {
            self.keep_comment(window, cx);
            cx.stop_propagation();
            cx.notify();
            return;
        }
        if command && key == "enter" && self.sheet.is_none() {
            let writing = self
                .fields
                .comment
                .read(cx)
                .focus_handle(cx)
                .is_focused(window);
            if let (true, Some(item)) = (writing, self.shown_detail().map(|d| d.item.clone())) {
                self.post_comment(item, window, cx);
                cx.stop_propagation();
                return;
            }
        }
        let handled = match key {
            "escape" => {
                if self.menu.take().is_none()
                    && self.sheet.take().is_none()
                    && !std::mem::take(&mut self.settings_open)
                {
                    if self.expanded {
                        self.expanded = false;
                    } else {
                        set_text(&self.fields.search, "", window, cx);
                        self.focus.focus(window, cx);
                    }
                }
                true
            }
            "1" | "2" | "3" if command && self.signed_in => {
                let area = match key {
                    "1" => Area::Activity,
                    "2" => Area::Code,
                    _ => Area::Projects,
                };
                self.show_area(area, cx);
                true
            }
            "f" if command && self.signed_in => {
                self.fields.search.update(cx, |f, cx| f.focus(window, cx));
                true
            }
            "up" | "down"
                if self.signed_in && self.sheet.is_none() && self.focus.is_focused(window) =>
            {
                self.step_list(if key == "up" { -1 } else { 1 }, cx);
                true
            }
            _ => false,
        };
        if handled {
            cx.stop_propagation();
            cx.notify();
        }
    }

    fn top_bar(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        let area = self.location.selection.area();
        let areas = [
            (Area::Activity, "Activity"),
            (Area::Code, "Code"),
            (Area::Projects, "Projects"),
        ];
        let back = self.button(
            "back",
            Btn::square("left", "Back (⌘[)").enabled(!self.back.is_empty()),
            cx,
            |this, _, cx| this.go_back(cx),
        );
        let forward = self.button(
            "forward",
            Btn::square("right", "Forward (⌘])").enabled(!self.forward.is_empty()),
            cx,
            |this, _, cx| this.go_forward(cx),
        );
        let tabs = self.segments("areas", &areas, area, cx, |this, area, _, cx| {
            this.show_area(area, cx)
        });
        let jump = self.button(
            "quick",
            Btn::new("Quick open  ⌘K").icon("search"),
            cx,
            |this, window, cx| this.open_quick(window, cx),
        );
        let refresh = self.button(
            "refresh",
            Btn::square("restart", "Refresh (⌘R)").busy(self.refreshing),
            cx,
            |this, _, cx| this.reload(cx),
        );
        let new = self.button(
            "new-pr",
            Btn::new("New Pull Request").icon("plus").primary(),
            cx,
            |this, window, cx| this.open_new_pull_request(None, window, cx),
        );
        let settings = self.button(
            "settings",
            Btn::square("gear", "Settings (⌘,)"),
            cx,
            |this, _, _| {
                this.settings_open = true;
            },
        );
        let updated = self
            .store
            .last_updated
            .map(|d| format!("Updated {}", ago(Some(d))))
            .unwrap_or_default();
        div()
            .flex()
            .flex_none()
            .items_center()
            .gap(px(8.))
            .h(px(48.))
            .pl(px(86.))
            .pr(px(12.))
            .border_b_1()
            .border_color(rgba(t.line))
            .child(back)
            .child(forward)
            .child(tabs)
            .child(div().flex_1())
            .when(self.demo, |d| d.child(chip("Demo", Some(t.amber))))
            .child(faint(updated))
            .child(jump)
            .child(new)
            .child(refresh)
            .child(settings)
    }

    fn side_row(
        &self,
        id: impl Into<ElementId>,
        image: &str,
        text: &str,
        count: String,
        selection: Selection,
        cx: &mut Context<Self>,
    ) -> Stateful<Div> {
        let t = th();
        let selected = self.location.selection == selection;
        self.pressable(id, cx, move |this, _, cx| this.show(selection.clone(), cx))
            .flex()
            .flex_none()
            .items_center()
            .gap(px(8.))
            .h(px(30.))
            .px(px(9.))
            .rounded(px(8.))
            .font_weight(FontWeight::MEDIUM)
            .text_color(rgb(if selected { t.text } else { t.text_2 }))
            .when(selected, |d| d.bg(rgba(t.raise_2)))
            .hover(|d| d.bg(rgba(t.raise_2)))
            .child(icon(
                image,
                14.,
                if selected { t.accent_text } else { t.text_3 },
            ))
            .child(div().flex_1().min_w_0().truncate().child(text.to_string()))
            .child(faint(count))
    }

    /// A repository in the sidebar, with the button that pins it to the top.
    fn repo_side_row(
        &self,
        id: (&'static str, usize),
        name: &str,
        pinned: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let open = self.store.repo_named(name).map_or(0, |r| r.open_prs);
        let count = if open > 0 {
            open.to_string()
        } else {
            String::new()
        };
        let repo = name.to_string();
        let pin = div()
            .flex_none()
            .invisible()
            .group_hover("side-repo", |d| d.visible())
            .child(
                self.pressable((id.0, id.1 + 1000), cx, move |this, _, _| {
                    let pins = &mut this.settings.pinned;
                    match pins.iter().position(|p| p == &repo) {
                        Some(at) => {
                            pins.remove(at);
                        }
                        None => pins.push(repo.clone()),
                    }
                    this.save_settings();
                })
                .aria_label(if pinned { "Unpin" } else { "Pin" })
                .child(icon(if pinned { "close" } else { "plus" }, 12., t.text_3)),
            );
        // Pinned ones have no owner heading, but their names are what matter in a narrow column.
        let short = name.split_once('/').map_or(name, |p| p.1);
        self.side_row(id, "repo", short, count, Selection::Repo(name.into()), cx)
            .group("side-repo")
            .child(pin)
            .into_any_element()
    }

    /// A sidebar heading that folds what is under it. Says whether that is to be shown.
    fn section(
        &self,
        rows: &mut Vec<AnyElement>,
        name: &str,
        starts_folded: bool,
        cx: &mut Context<Self>,
    ) -> bool {
        // `folded` records the headings that are not as they start.
        let folded = self.settings.folded.iter().any(|f| f == name) != starts_folded;
        let name = SharedString::from(name.to_string());
        let heading = name.clone();
        rows.push(
            self.pressable(name.clone(), cx, move |this, _, _| {
                let changed = &mut this.settings.folded;
                match changed.iter().position(|f| f.as_str() == name.as_ref()) {
                    Some(at) => {
                        changed.remove(at);
                    }
                    None => changed.push(name.to_string()),
                }
                this.save_settings();
            })
            .flex()
            .flex_none()
            .items_center()
            .child(label(heading).flex_1())
            .child(icon(
                if folded { "right" } else { "chevron" },
                10.,
                th().text_3,
            ))
            .into_any_element(),
        );
        !folded
    }

    /// The tabs of the repository on show, under its row.
    fn repo_tab_rows(&self, rows: &mut Vec<AnyElement>, name: &str, cx: &mut Context<Self>) {
        if self.location.selection != Selection::Repo(name.into()) {
            return;
        }
        let t = th();
        for (index, tab) in crate::app::state::RepoTab::ALL.into_iter().enumerate() {
            let repo = name.to_string();
            let chosen = self.location.repo_tab == tab;
            rows.push(
                self.pressable(("side-tab", index), cx, move |this, _, cx| {
                    this.open_repo(&repo, tab, cx)
                })
                .flex()
                .flex_none()
                .items_center()
                .h(px(24.))
                .pl(px(30.))
                .rounded(px(7.))
                .text_size(px(12.))
                .text_color(rgb(if chosen { t.text } else { t.text_2 }))
                .when(chosen, |d| d.bg(rgba(t.raise_2)))
                .hover(|d| d.bg(rgba(t.raise_2)))
                .child(tab.title())
                .into_any_element(),
            );
        }
    }

    fn sidebar(&mut self, narrow: bool, cx: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        let number = |n: i64| if n > 0 { n.to_string() } else { String::new() };
        let mut rows: Vec<AnyElement> = Vec::new();
        rows.push(
            self.side_row(
                "overview",
                "home",
                "Overview",
                String::new(),
                Selection::Overview,
                cx,
            )
            .into_any_element(),
        );
        rows.push(
            self.side_row(
                "inbox",
                "inbox",
                "Notifications",
                number(self.store.unread() as i64),
                Selection::Inbox,
                cx,
            )
            .into_any_element(),
        );
        rows.push(label("PULL REQUESTS").into_any_element());
        for (index, filter) in PrFilter::ALL.into_iter().enumerate() {
            let count = self.store.pulls.get(&filter).map_or(0, ItemPages::count);
            let image = ["eye", "user", "clock", "folder", "comment"][index];
            rows.push(
                self.side_row(
                    ("pulls", index),
                    image,
                    filter.title(),
                    number(count),
                    Selection::Pulls(filter),
                    cx,
                )
                .into_any_element(),
            );
        }
        let mut busy: Vec<(String, usize)> = Vec::new();
        let mut seen = std::collections::HashSet::new();
        for item in self.store.pulls.values().flat_map(|p| &p.items) {
            if !seen.insert(item.id.as_str()) {
                continue;
            }
            match busy.iter_mut().find(|b| b.0 == item.repo) {
                Some(found) => found.1 += 1,
                None => busy.push((item.repo.clone(), 1)),
            }
        }
        busy.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        if busy.is_empty() || !self.section(&mut rows, "BY REPOSITORY", false, cx) {
            busy.clear();
        }
        for (index, (repo, count)) in busy.into_iter().take(8).enumerate() {
            let name = repo.clone();
            let chosen = self.location.pr_repo.as_ref() == Some(&repo);
            rows.push(
                self.pressable(("by-repo", index), cx, move |this, _, cx| {
                    this.show(Selection::Pulls(PrFilter::Involved), cx);
                    let mut location = this.location.clone();
                    location.pr_repo = Some(name.clone());
                    this.go(location, cx);
                })
                .flex()
                .flex_none()
                .items_center()
                .gap(px(8.))
                .h(px(28.))
                .px(px(9.))
                .rounded(px(8.))
                .when(chosen, |d| d.bg(rgba(t.raise_2)))
                .hover(|d| d.bg(rgba(t.raise_2)))
                .child(icon("repo", 13., t.text_3))
                .child(
                    div().flex_1().min_w_0().truncate().child(
                        repo.split_once('/')
                            .map_or(repo.clone(), |p| p.1.to_string()),
                    ),
                )
                .child(faint(count.to_string()))
                .into_any_element(),
            );
        }
        rows.push(label("ISSUES").into_any_element());
        rows.push(
            self.side_row(
                "issues",
                "issue",
                "Assigned to Me",
                number(self.store.issues.count()),
                Selection::Issues,
                cx,
            )
            .into_any_element(),
        );
        for (heading, closed, id) in [
            ("PROJECTS", false, "project"),
            ("CLOSED PROJECTS", true, "closed"),
        ] {
            let found: Vec<(String, String, i64)> = self
                .store
                .projects
                .iter()
                .filter(|p| p.closed == closed)
                .map(|p| (p.id.clone(), p.title.clone(), p.item_count))
                .collect();
            // Projects keeps its heading even with none open, to reach the page by.
            if (closed && found.is_empty()) || !self.section(&mut rows, heading, closed, cx) {
                continue;
            }
            if !closed {
                rows.push(
                    self.side_row(
                        "all-projects",
                        "board",
                        "All Projects",
                        String::new(),
                        Selection::Projects,
                        cx,
                    )
                    .into_any_element(),
                );
            }
            for (index, (project, name, count)) in found.into_iter().enumerate() {
                rows.push(
                    self.side_row(
                        (id, index),
                        "board",
                        &name,
                        number(count),
                        Selection::Project(project),
                        cx,
                    )
                    .into_any_element(),
                );
            }
        }
        rows.push(
            self.side_row(
                "repositories",
                "repo",
                "All Repositories",
                number(self.store.repos.len() as i64),
                Selection::Repositories,
                cx,
            )
            .into_any_element(),
        );
        let workflows = self.section(&mut rows, "WORKFLOWS", false, cx);
        for (index, filter) in RunFilter::ALL.into_iter().enumerate() {
            if !workflows {
                break;
            }
            let count = self
                .store
                .runs
                .iter()
                .filter(|r| filter != RunFilter::All && filter.includes(r))
                .count();
            rows.push(
                self.side_row(
                    ("runs", index),
                    "bolt",
                    filter.title(),
                    number(count as i64),
                    Selection::Runs(filter),
                    cx,
                )
                .into_any_element(),
            );
        }
        // The repositories with something going on, then the most recently pushed.
        let mut troubled: Vec<(String, RunState)> = Vec::new();
        for run in &self.store.runs {
            if (run.state() == RunState::Failure || run.state().active())
                && !troubled.iter().any(|t| t.0 == run.repo())
            {
                troubled.push((run.repo().to_string(), run.state()));
            }
        }
        if !troubled.is_empty() && self.section(&mut rows, "FAILING OR RUNNING", false, cx) {
            for (index, (repo, state)) in troubled.into_iter().take(5).enumerate() {
                let name = repo.clone();
                rows.push(
                    self.pressable(("troubled", index), cx, move |this, _, cx| {
                        this.open_repo(&name, crate::app::state::RepoTab::Actions, cx)
                    })
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(8.))
                    .h(px(28.))
                    .px(px(9.))
                    .rounded(px(8.))
                    .hover(|d| d.bg(rgba(t.raise_2)))
                    .child(dot(run_color(state)))
                    .child(
                        div().flex_1().min_w_0().truncate().child(
                            repo.split_once('/')
                                .map_or(repo.clone(), |p| p.1.to_string()),
                        ),
                    )
                    .into_any_element(),
                );
            }
        }
        rows.push(
            div()
                .flex_none()
                .pt(px(8.))
                .child(gpui_kit::component::input::Input::new(
                    &self.fields.filter_repos,
                ))
                .into_any_element(),
        );
        let filter = self.fields.filter_repos.read(cx).value().to_lowercase();
        let pinned = self.settings.pinned.clone();
        let shown: Vec<&String> = pinned
            .iter()
            .filter(|p| p.to_lowercase().contains(&filter))
            .collect();
        if !shown.is_empty() && self.section(&mut rows, "PINNED", false, cx) {
            for (index, name) in shown.into_iter().enumerate() {
                rows.push(self.repo_side_row(("pinned", index), name, true, cx));
                self.repo_tab_rows(&mut rows, name, cx);
            }
        }
        // Every repository, under its owner: one's own first, then the rest by name.
        let me = self
            .store
            .viewer
            .as_ref()
            .map_or(String::new(), |v| v.login.clone());
        let mut owners: Vec<(String, Vec<String>)> = Vec::new();
        for repo in &self.store.repos {
            let name = &repo.full_name;
            if pinned.contains(name) || !name.to_lowercase().contains(&filter) {
                continue;
            }
            let owner = name.split_once('/').map_or("", |p| p.0);
            match owners.iter_mut().find(|o| o.0 == owner) {
                Some(found) => found.1.push(name.clone()),
                None => owners.push((owner.to_string(), vec![name.clone()])),
            }
        }
        owners.sort_by_key(|o| (o.0 != me, o.0.to_lowercase()));
        if owners.is_empty() && !filter.is_empty() {
            rows.push(
                faint("No matching repository")
                    .px(px(12.))
                    .into_any_element(),
            );
        }
        let mut index = 0;
        for (owner, mut names) in owners {
            if !self.section(&mut rows, &owner.to_uppercase(), false, cx) {
                continue;
            }
            names.sort_by_key(|n| n.to_lowercase());
            for name in names {
                rows.push(self.repo_side_row(("repo", index), &name, false, cx));
                self.repo_tab_rows(&mut rows, &name, cx);
                index += 1;
            }
        }
        let viewer = self.store.viewer.clone().unwrap_or_default();
        let avatar = self.avatar(&viewer.login, 22., cx);
        div()
            .flex()
            .flex_col()
            .flex_none()
            .w(px(if narrow { 215. } else { 250. }))
            .border_r_1()
            .border_color(rgba(t.line))
            .child(
                div()
                    .id("sidebar")
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .gap(px(2.))
                    .p(px(10.))
                    .overflow_y_scroll()
                    .children(rows),
            )
            .when(
                self.updater != crate::update::State::Idle
                    && self.updater != crate::update::State::UpToDate,
                |d| {
                    let offer = matches!(self.updater, crate::update::State::Available(_));
                    d.child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(6.))
                            .px(px(14.))
                            .py(px(8.))
                            .child(faint(self.updater.label()))
                            .when(offer, |d| {
                                d.child(self.button(
                                    "install",
                                    Btn::new("Install and Relaunch").primary(),
                                    cx,
                                    |this, _, cx| this.install_update(cx),
                                ))
                            }),
                    )
                },
            )
            .child(
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(8.))
                    .p(px(12.))
                    .border_t_1()
                    .border_color(rgba(t.line))
                    .child(avatar)
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .truncate()
                            .child(viewer.name.unwrap_or_else(|| viewer.login.clone())),
                    )
                    .child(self.account_menu(viewer.login.clone(), cx)),
            )
    }

    fn account_menu(&self, login: String, cx: &mut Context<Self>) -> Div {
        let rows = vec![
            self.menu_row(
                "account-settings",
                false,
                "Settings…",
                cx,
                |this, _, _| this.settings_open = true,
            ),
            self.menu_row("account-refresh", false, "Refresh", cx, |this, _, cx| {
                this.reload(cx)
            }),
            self.menu_row(
                "account-profile",
                false,
                "Your GitHub Profile",
                cx,
                move |_, _, cx| cx.open_url(&format!("https://github.com/{login}")),
            ),
            self.menu_row("account-out", false, "Sign Out", cx, |this, _, _| {
                let text = if this.demo {
                    "Leave the demo?"
                } else {
                    "PRimeRust forgets this account on this Mac."
                };
                this.confirm("Sign out", text, "Sign Out", |this, _| {
                    this.sign_out(None);
                    this.starting = false;
                });
            }),
        ];
        self.drop_down("account", Btn::square("gear", "Account"), rows, cx)
    }

    fn banners(&mut self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = th();
        let mut banners = Vec::new();
        let limit = self.client.as_ref().and_then(|c| {
            c.rate_status().limit(
                &[crate::rate::Resource::Core, crate::rate::Resource::Graphql],
                chrono::Utc::now(),
            )
        });
        let messages = [
            limit.map(|l| (l.message(), false)),
            self.banner.clone().map(|b| (b, true)),
        ];
        for (index, (message, closable)) in messages.into_iter().flatten().enumerate() {
            let close = closable.then(|| {
                self.button(
                    ("close-banner", index),
                    Btn::square("close", "Dismiss"),
                    cx,
                    |this, _, _| this.banner = None,
                )
            });
            banners.push(
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(8.))
                    .mx(px(12.))
                    .mt(px(10.))
                    .px(px(12.))
                    .py(px(6.))
                    .rounded(px(10.))
                    .bg(rgba(if closable { t.red } else { t.amber } << 8 | 0x1c))
                    .child(icon("warning", 14., if closable { t.red } else { t.amber }))
                    .child(div().flex_1().min_w_0().child(message))
                    .children(close)
                    .into_any_element(),
            );
        }
        banners
    }

    /// The sidebar and what the chosen page holds.
    fn shell(&mut self, window: &mut Window, cx: &mut Context<Self>) -> Div {
        let width = window.viewport_size().width;
        let narrow = width < px(1180.);
        let banners = self.banners(cx);
        let expanded = self.expanded && matches!(self.location.top(), Some(Route::Item(_)));
        let body = self.page_body(expanded, window, cx);
        let sidebar = (!expanded).then(|| self.sidebar(narrow, cx));
        div()
            .flex()
            .flex_col()
            .size_full()
            .child(self.top_bar(cx))
            .child(
                div().flex().flex_1().min_h_0().children(sidebar).child(
                    div()
                        .flex()
                        .flex_col()
                        .flex_1()
                        .min_w_0()
                        .min_h_0()
                        .children(banners)
                        .child(
                            div()
                                .flex()
                                .flex_1()
                                .min_h_0()
                                .gap(px(12.))
                                .p(px(12.))
                                .child(body.0)
                                .children(body.1),
                        ),
                ),
            )
    }
}

impl Render for Main {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        if std::mem::take(&mut self.search_reset) {
            set_text(&self.fields.search, "", window, cx);
        }
        self.follow_item(window, cx);
        let body = if self.signed_in {
            self.shell(window, cx)
        } else {
            self.sign_in_page(cx)
        };
        let settings = self.settings_open.then(|| self.settings_window(cx));
        let sheet = self.sheet_window(window, cx);
        let quick = self.quick_window(window, cx);
        div()
            .id("window")
            .track_focus(&self.focus)
            .capture_key_down(cx.listener(Self::key))
            .on_action(cx.listener(|this, _: &QuickOpen, window, cx| {
                if this.signed_in {
                    this.open_quick(window, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &Refresh, _, cx| this.reload(cx)))
            .on_action(cx.listener(|this, _: &Back, _, cx| this.go_back(cx)))
            .on_action(cx.listener(|this, _: &Forward, _, cx| this.go_forward(cx)))
            .on_action(cx.listener(|this, _: &NewPullRequest, window, cx| {
                if this.signed_in {
                    this.open_new_pull_request(None, window, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &NewIssue, window, cx| {
                if this.signed_in {
                    // In the repository being looked at, or that of what is picked.
                    let repo = match (&this.location.selection, this.location.top()) {
                        (_, Some(Route::Item(item))) => Some(item.repo.clone()),
                        (Selection::Repo(name), _) => Some(name.clone()),
                        _ => None,
                    };
                    match repo.filter(|r| !r.is_empty()) {
                        Some(repo) => this.open_new_issue(repo, window, cx),
                        None => this.toast("Open a repository first.", cx),
                    }
                    cx.notify();
                }
            }))
            .on_action(cx.listener(|this, _: &OpenSettings, _, cx| {
                this.settings_open = true;
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &CheckForUpdates, _, cx| {
                this.settings_open = true;
                this.settings_tab = 2;
                this.check_for_updates(true, cx);
            }))
            .relative()
            .size_full()
            .bg(rgb(t.page))
            .text_color(rgb(t.text))
            .font_family("Inter")
            .text_size(px(13.))
            .child(body)
            .children(settings)
            .children(sheet)
            .children(quick)
            .when_some(self.toast.clone(), |d, toast| {
                d.child(
                    div()
                        .absolute()
                        .bottom(px(18.))
                        .left_0()
                        .w_full()
                        .flex()
                        .justify_center()
                        .child(
                            div()
                                .px(px(16.))
                                .py(px(9.))
                                .rounded(px(10.))
                                .bg(rgb(t.card))
                                .border_1()
                                .border_color(rgba(t.line_2))
                                .shadow_lg()
                                .child(toast),
                        ),
                )
            })
    }
}

/// The icons, built into the program.
struct Icons;

macro_rules! icons {
    ($($name:literal),* $(,)?) => {
        fn icon_bytes(path: &str) -> Option<&'static [u8]> {
            match path {
                $(concat!("icons/", $name, ".svg") => {
                    Some(include_bytes!(concat!("../../assets/icons/", $name, ".svg")))
                })*
                _ => None,
            }
        }
    };
}

icons!(
    "board", "bolt", "check", "chevron", "clock", "close", "comment", "commit", "copy", "down",
    "download", "expand", "eye", "file", "folder", "gear", "github", "globe", "home", "inbox",
    "issue", "key", "left", "list", "more", "open", "play", "plus", "power", "pr", "repo",
    "restart", "right", "search", "spinner", "stop", "tag", "trash", "up", "user", "warning",
);

impl AssetSource for Icons {
    fn load(&self, path: &str) -> gpui_kit::Result<Option<Cow<'static, [u8]>>> {
        // The components ask for their own icons, such as a text field's clear button.
        match icon_bytes(path) {
            Some(bytes) => Ok(Some(Cow::Borrowed(bytes))),
            None => gpui_kit::assets::Assets.load(path),
        }
    }

    fn list(&self, _: &str) -> gpui_kit::Result<Vec<SharedString>> {
        Ok(Vec::new())
    }
}

fn menus() -> Vec<Menu> {
    let menu = |name: &'static str, items: Vec<MenuItem>| Menu {
        name: name.into(),
        items,
        disabled: false,
    };
    use gpui_kit::component::input::{Copy, Cut, Paste, Redo, SelectAll, Undo};
    vec![
        menu(
            "PRimeRust",
            vec![
                MenuItem::action("Check for Updates…", CheckForUpdates),
                MenuItem::action("Settings…", OpenSettings),
                MenuItem::separator(),
                MenuItem::action("Quit PRimeRust", Quit),
            ],
        ),
        menu(
            "File",
            vec![
                MenuItem::action("New Pull Request", NewPullRequest),
                MenuItem::action("New Issue", NewIssue),
            ],
        ),
        menu(
            "Edit",
            vec![
                MenuItem::os_action("Undo", Undo, OsAction::Undo),
                MenuItem::os_action("Redo", Redo, OsAction::Redo),
                MenuItem::separator(),
                MenuItem::os_action("Cut", Cut, OsAction::Cut),
                MenuItem::os_action("Copy", Copy, OsAction::Copy),
                MenuItem::os_action("Paste", Paste, OsAction::Paste),
                MenuItem::os_action("Select All", SelectAll, OsAction::SelectAll),
            ],
        ),
        menu(
            "View",
            vec![
                MenuItem::action("Quick Open…", QuickOpen),
                MenuItem::action("Refresh", Refresh),
                MenuItem::separator(),
                MenuItem::action("Back", Back),
                MenuItem::action("Forward", Forward),
            ],
        ),
        menu(
            "Window",
            vec![
                MenuItem::action("Minimize", Minimize),
                MenuItem::action("Close", CloseWindow),
            ],
        ),
    ]
}

/// Opens the window and stays until the app is quit. Closing the window only hides it, so that the
/// menu bar item and notifications carry on.
pub fn run() {
    gpui_kit::application().with_assets(Icons).run(move |cx| {
        gpui_kit::init(cx);
        if let Err(error) = cx
            .text_system()
            .add_fonts(FONTS.iter().map(|f| Cow::Borrowed(*f)).collect())
        {
            eprintln!("cannot load the fonts: {error}");
        }
        cx.bind_keys([
            KeyBinding::new("cmd-q", Quit, None),
            KeyBinding::new("cmd-m", Minimize, None),
            KeyBinding::new("cmd-w", CloseWindow, None),
            KeyBinding::new("cmd-k", QuickOpen, None),
            KeyBinding::new("cmd-p", QuickOpen, None),
            KeyBinding::new("cmd-n", NewIssue, None),
            KeyBinding::new("cmd-r", Refresh, None),
            KeyBinding::new("cmd-[", Back, None),
            KeyBinding::new("cmd-]", Forward, None),
            KeyBinding::new("cmd-shift-n", NewPullRequest, None),
            KeyBinding::new("cmd-,", OpenSettings, None),
        ]);
        crate::mac::start_notifications();
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(Bounds::centered(
                None,
                size(px(1360.), px(860.)),
                cx,
            ))),
            window_min_size: Some(size(px(1000.), px(600.))),
            titlebar: Some(TitlebarOptions {
                title: Some("PRimeRust".into()),
                appears_transparent: true,
                traffic_light_position: Some(point(px(16.), px(17.))),
            }),
            ..Default::default()
        };
        cx.on_action(|_: &Quit, cx| cx.quit());
        gpui_kit::open_window(options, cx, move |window, cx| {
            let main = cx.new(|cx| Main::new(window, cx));
            theme::follow(main.read(cx).settings.appearance, window, cx);
            // To look at the menu bar panel without a pointer on the menu bar.
            if std::env::args().any(|a| a == "--panel") {
                crate::mac::press(crate::mac::Press::Panel(2000., 40.));
            }
            window.on_window_should_close(cx, |_, cx| {
                cx.hide();
                false
            });
            let handle = window.window_handle();
            cx.on_action(move |_: &Minimize, cx| {
                let _ = handle.update(cx, |_, window, _| window.minimize_window());
            });
            cx.on_action(|_: &CloseWindow, cx| cx.hide());
            main
        })
        .detach_and_log_err(cx);
        cx.set_menus(menus());
        cx.activate(true);
    });
}
