//! The list column: pull requests, issues, workflow runs and the inbox, grouped by repository.

use super::controls::*;
use super::theme::th;
use crate::app::state::{OpenList, Route, Selection};
use crate::app::Main;
use crate::model::*;
use gpui_kit::component::input::Input;
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;

/// Keeps the order the items came in, gathered under their repository.
fn by_repo<T>(items: Vec<T>, repo: impl Fn(&T) -> String) -> Vec<(String, Vec<T>)> {
    let mut groups: Vec<(String, Vec<T>)> = Vec::new();
    for item in items {
        let name = repo(&item);
        match groups.iter_mut().find(|g| g.0 == name) {
            Some(group) => group.1.push(item),
            None => groups.push((name, vec![item])),
        }
    }
    groups
}

impl Main {
    pub(super) fn page_body(
        &mut self,
        expanded: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> (AnyElement, Option<AnyElement>) {
        let selection = self.location.selection.clone();
        let listed = matches!(
            selection,
            Selection::Pulls(_) | Selection::Issues | Selection::Runs(_) | Selection::Inbox
        );
        if expanded {
            return (self.detail_pane(window, cx), None);
        }
        if selection == Selection::Inbox {
            let column = self.list_pane(cx);
            let detail = self.detail_pane(window, cx);
            let detail = match self.notification_bar(cx) {
                Some(bar) => div()
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_w_0()
                    .min_h_0()
                    .gap(px(8.))
                    .child(bar)
                    .child(detail)
                    .into_any_element(),
                None => detail,
            };
            return (column, Some(detail));
        }
        if listed {
            let column = self.list_pane(cx);
            return (column, Some(self.detail_pane(window, cx)));
        }
        if self.location.top().is_some() {
            return (self.detail_pane(window, cx), None);
        }
        let page = match selection {
            Selection::Overview => self.overview_page(cx),
            Selection::Repositories => self.repositories_page(cx),
            Selection::Repo(name) => self.repo_page(&name, window, cx),
            Selection::Projects => self.projects_page(cx),
            Selection::Project(id) => self.project_page(&id, window, cx),
            _ => div().into_any_element(),
        };
        (page, None)
    }

    /// Why the thread on show arrived, and what can be done with it.
    fn notification_bar(&mut self, cx: &mut Context<Self>) -> Option<Div> {
        let number = match self.location.top()? {
            Route::Item(item) => (item.repo.clone(), item.number),
            _ => return None,
        };
        let note = self
            .store
            .inbox
            .items
            .iter()
            .find(|n| n.repo == number.0 && n.number() == Some(number.1))?
            .clone();
        let (read, done) = (note.id.clone(), note.id.clone());
        let mark = note.unread.then(|| {
            self.button(
                "bar-read",
                Btn::new("Mark Read").icon("eye"),
                cx,
                move |this, _, cx| this.mark_read(&read, cx),
            )
        });
        let finish = self.button(
            "bar-done",
            Btn::new("Done").icon("check"),
            cx,
            move |this, _, cx| this.mark_done(&done, cx),
        );
        Some(
            card()
                .flex_row()
                .flex_none()
                .items_center()
                .gap(px(8.))
                .px(px(12.))
                .py(px(6.))
                .child(chip(note.reason_name(), Some(th().blue)))
                .child(div().flex_1().min_w_0().truncate().child(muted(format!(
                    "{} · {}",
                    note.type_name(),
                    note.repo
                ))))
                .children(mark)
                .child(finish),
        )
    }

    pub(super) fn search_text(&self, cx: &App) -> String {
        self.fields.search.read(cx).value().to_string()
    }

    /// By repository, or as one group without a heading when grouping is off.
    fn gathered<T>(&self, items: Vec<T>, repo: impl Fn(&T) -> String) -> Vec<(String, Vec<T>)> {
        if self.settings.group_by_repo {
            by_repo(items, repo)
        } else {
            vec![(String::new(), items)]
        }
    }

    /// The rows the list shows, in the order they are on screen.
    fn listed_routes(&self, cx: &App) -> Vec<Route> {
        let search = self.search_text(cx);
        let grouped = |items: Vec<WorkItem>| -> Vec<Route> {
            self.gathered(items, |i| i.repo.clone())
                .into_iter()
                .filter(|g| !self.collapsed.contains(&g.0))
                .flat_map(|g| g.1)
                .map(|i| Route::Item(Box::new(i)))
                .collect()
        };
        match &self.location.selection {
            Selection::Pulls(_) | Selection::Issues => grouped(self.listed_items(&search).0),
            Selection::Runs(filter) => {
                let runs: Vec<Run> = self
                    .store
                    .runs
                    .iter()
                    .filter(|r| filter.includes(r) && r.matches(&search))
                    .cloned()
                    .collect();
                self.gathered(runs, |r| r.repo().to_string())
                    .into_iter()
                    .filter(|g| !self.collapsed.contains(&g.0))
                    .flat_map(|g| g.1)
                    .map(|r| Route::Run(Box::new(r)))
                    .collect()
            }
            Selection::Inbox => self
                .gathered(self.listed_notifications(&search), |n| n.repo.clone())
                .into_iter()
                .filter(|g| !self.collapsed.contains(&g.0))
                .flat_map(|g| g.1)
                .map(|n| Route::Notification(Box::new(n)))
                .collect(),
            _ => Vec::new(),
        }
    }

    pub(super) fn step_list(&mut self, by: i64, cx: &mut Context<Self>) {
        let routes = self.listed_routes(cx);
        if routes.is_empty() {
            return;
        }
        let current = self.location.selected.as_ref().map(Route::key);
        let at = routes.iter().position(|r| Some(r.key()) == current).or_else(|| {
            // A notification is replaced by what it is about once that is read.
            let Some(Route::Item(item)) = &self.location.selected else { return None };
            routes.iter().position(|r| {
                matches!(r, Route::Notification(n) if n.repo == item.repo && n.number() == Some(item.number))
            })
        });
        let next = match at {
            Some(at) => (at as i64 + by).clamp(0, routes.len() as i64 - 1) as usize,
            None => 0,
        };
        self.select(routes[next].clone(), cx);
    }

    /// The pull requests or issues of the current page, and whether there are more to load.
    fn listed_items(&self, search: &str) -> (Vec<WorkItem>, bool, bool, Option<String>) {
        let (pages, loading, error) = match &self.location.selection {
            Selection::Pulls(filter) => match self.history_key(*filter) {
                Some(key) => {
                    let load = self.store.history.get(&key);
                    (
                        load.and_then(|l| l.value.clone()).unwrap_or_default(),
                        load.is_some_and(|l| l.loading),
                        load.and_then(|l| l.error.clone()),
                    )
                }
                None => (
                    self.store.open_list(OpenList::Pulls(*filter)),
                    self.refreshing,
                    None,
                ),
            },
            _ => (
                self.store.open_list(OpenList::Issues),
                self.refreshing,
                self.store.issues_error.clone(),
            ),
        };
        let more = pages.has_more;
        let mut items: Vec<WorkItem> = pages
            .items
            .into_iter()
            .filter(|i| i.matches(search))
            .filter(|item| {
                !matches!(self.location.selection, Selection::Issues)
                    || match self.store.issue_filter {
                        1 => self
                            .store
                            .viewer
                            .as_ref()
                            .is_some_and(|v| item.assignees.contains(&v.login)),
                        2 => item.assignees.is_empty(),
                        _ => true,
                    }
            })
            .collect();
        match self.settings.list_sort {
            1 => items.sort_by(|a, b| (&a.repo, a.number).cmp(&(&b.repo, b.number))),
            2 => items.sort_by_key(|i| i.title.to_lowercase()),
            _ => items.sort_by_key(|i| std::cmp::Reverse(i.updated_at)),
        }
        (items, more, loading, error)
    }

    fn listed_notifications(&self, search: &str) -> Vec<Notification> {
        let inbox = &self.store.inbox;
        inbox
            .items
            .iter()
            .filter(|n| {
                !self.store.personal.snoozed.contains_key(&n.id)
                    && (!inbox.unread_only || n.unread)
                    && reason_matches(inbox.reason, &n.reason)
                    && n.matches(search)
            })
            .cloned()
            .collect()
    }

    fn group_heading(
        &mut self,
        index: usize,
        repo: &str,
        count: usize,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let folded = self.collapsed.contains(repo);
        let name = repo.to_string();
        self.pressable(("group", index), cx, move |this, _, _| {
            if !this.collapsed.remove(&name) {
                this.collapsed.insert(name.clone());
            }
        })
        .flex()
        .flex_none()
        .items_center()
        .gap(px(6.))
        .px(px(14.))
        .pt(px(10.))
        .pb(px(3.))
        .text_size(px(11.))
        .font_weight(FontWeight::SEMIBOLD)
        .text_color(rgb(t.text_3))
        .child(icon(
            if folded { "right" } else { "chevron" },
            11.,
            t.text_3,
        ))
        .child(div().flex_1().min_w_0().truncate().child(repo.to_string()))
        .child(count.to_string())
        .into_any_element()
    }

    pub(super) fn item_row(
        &mut self,
        id: (&'static str, usize),
        item: WorkItem,
        cx: &mut Context<Self>,
        drill: bool,
    ) -> AnyElement {
        let t = th();
        let route = Route::Item(Box::new(item.clone()));
        let selected =
            !drill && self.location.selected.as_ref().map(Route::key) == Some(route.key());
        let under = format!(
            "#{} · {} · {}",
            item.number,
            item.author,
            ago(item.updated_at)
        );
        let comments = item.comment_count;
        let assignees = (item.kind == ItemKind::Issue).then(|| {
            let names = &item.assignees;
            let tip = if names.is_empty() {
                "Unassigned".to_owned()
            } else {
                format!("Assigned to @{}", names.join(", @"))
            };
            let mut people = div()
                .id(("assignees", id.1))
                .flex()
                .flex_none()
                .items_center()
                .aria_label(tip.clone())
                .tooltip(move |window, cx| Tooltip::new(tip.clone()).build(window, cx));
            if names.is_empty() {
                people = people.child(
                    div()
                        .size(px(19.))
                        .flex()
                        .items_center()
                        .justify_center()
                        .rounded_full()
                        .border_1()
                        .border_color(rgba(t.line_2))
                        .child(icon("user", 12., t.text_3)),
                );
            }
            let limit = if drill { 10 } else { 3 };
            for (n, login) in names.iter().take(limit).enumerate() {
                people = people.child(
                    div()
                        .flex_none()
                        .rounded_full()
                        .bg(rgb(t.card))
                        .p(px(1.))
                        .when(n > 0, |d| d.ml(px(-5.)))
                        .child(self.avatar(login, 19., cx)),
                );
            }
            if names.len() > limit {
                people = people.child(faint(format!("+{}", names.len() - limit)));
            }
            people
        });
        let under = if !drill && !self.settings.group_by_repo && item.kind == ItemKind::Issue {
            format!("{} · {under}", item.repo)
        } else {
            under
        };
        list_row(id, item_icon(&item), &item.title, under, selected)
            .children(
                item.labels
                    .iter()
                    .take(if drill { 4 } else { 1 })
                    .map(|l| label_chip(&l.name, &l.color)),
            )
            .children(assignees)
            .when(item.is_draft, |d| d.child(chip("Draft", None)))
            .when(comments > 0, |d| {
                d.child(
                    div()
                        .flex()
                        .flex_none()
                        .items_center()
                        .gap(px(3.))
                        .child(icon("comment", 11., t.text_3))
                        .child(faint(comments.to_string())),
                )
            })
            .when(item.review == ReviewStatus::Approved, |d| {
                d.child(icon("check", 13., t.green))
            })
            .when(item.review == ReviewStatus::ChangesRequested, |d| {
                d.child(icon("warning", 13., t.red))
            })
            .when_some(ci_color(item.ci), |d, color| d.child(dot(color)))
            .on_click(cx.listener(move |this, _, _, cx| {
                if drill {
                    this.open(route.clone(), cx);
                } else {
                    this.select(route.clone(), cx);
                }
                cx.notify();
            }))
            .into_any_element()
    }

    pub(super) fn run_row(
        &mut self,
        id: (&'static str, usize),
        run: Run,
        cx: &mut Context<Self>,
        drill: bool,
    ) -> AnyElement {
        let route = Route::Run(Box::new(run.clone()));
        let selected =
            !drill && self.location.selected.as_ref().map(Route::key) == Some(route.key());
        let under = format!(
            "{} #{} · {} · {}",
            run.workflow(),
            run.run_number,
            run.head_branch.as_deref().unwrap_or(""),
            ago(Some(run.created_at))
        );
        list_row(
            id,
            dot(run_color(run.state())),
            &run.display_title,
            under,
            selected,
        )
        .child(chip(run.state().label(), Some(run_color(run.state()))))
        .on_click(cx.listener(move |this, _, _, cx| {
            if drill {
                this.open(route.clone(), cx);
            } else {
                this.select(route.clone(), cx);
            }
            cx.notify();
        }))
        .into_any_element()
    }

    pub(super) fn load_more_row(
        &mut self,
        id: &'static str,
        cx: &mut Context<Self>,
        press: impl Fn(&mut Self, &mut Window, &mut Context<Self>) + 'static,
        busy: bool,
    ) -> AnyElement {
        div()
            .flex()
            .flex_none()
            .justify_center()
            .p(px(8.))
            .child(self.button(id, Btn::new("Load more").busy(busy), cx, press))
            .into_any_element()
    }

    fn inbox_row(
        &mut self,
        index: usize,
        note: Notification,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let selected = match &self.location.selected {
            Some(Route::Notification(n)) => n.id == note.id,
            Some(Route::Item(i)) => i.repo == note.repo && note.number() == Some(i.number),
            _ => false,
        };
        let under = format!(
            "{} · {} · {}",
            note.reason_name(),
            note.type_name(),
            ago(note.updated_at)
        );
        let lead = div()
            .flex_none()
            .size(px(7.))
            .rounded_full()
            .when(note.unread, |d| d.bg(rgb(t.blue)));
        let done_id = note.id.clone();
        let done = self.button(
            ("done", index),
            Btn::square("check", "Mark as done"),
            cx,
            move |this, _, cx| this.mark_done(&done_id, cx),
        );
        let read_id = note.id.clone();
        let read = note.unread.then(|| {
            self.button(
                ("read", index),
                Btn::square("eye", "Mark as read"),
                cx,
                move |this, _, cx| this.mark_read(&read_id, cx),
            )
        });
        let head = match note.number() {
            Some(n) => format!("{} #{n}", note.title),
            None => note.title.clone(),
        };
        let route = Route::Notification(Box::new(note.clone()));
        let chosen = note.clone();
        list_row(("note", index), lead, &head, under, selected)
            .child(
                self.button(("later", index), Btn::new("…"), cx, move |this, w, cx| {
                    this.later(chosen.clone(), w, cx)
                }),
            )
            .children(read)
            .child(done)
            .on_click(cx.listener(move |this, _, _, cx| {
                // Nothing here shows a release or a discussion, so it opens on GitHub.
                if note.kind().is_none() {
                    this.mark_read(&note.id, cx);
                    if let Some(url) = note.web_url() {
                        cx.open_url(&url);
                    }
                } else {
                    this.select(route.clone(), cx);
                }
                cx.notify();
            }))
            .into_any_element()
    }

    fn list_pane(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let selection = self.location.selection.clone();
        let search = self.search_text(cx);
        let mut header: Vec<AnyElement> = Vec::new();
        let mut rows: Vec<AnyElement> = Vec::new();
        let mut head_buttons: Vec<AnyElement> = Vec::new();
        match &selection {
            Selection::Pulls(_) | Selection::Issues => {
                if matches!(selection, Selection::Pulls(_)) {
                    let states: Vec<(PrState, &str)> =
                        PrState::ALL.iter().map(|s| (*s, s.title())).collect();
                    header.push(
                        self.segments(
                            "pr-state",
                            &states,
                            self.location.pr_state,
                            cx,
                            |this, state, _, cx| {
                                let mut location = this.location.clone();
                                location.pr_state = state;
                                location.selected = None;
                                location.path.clear();
                                this.go(location, cx);
                            },
                        )
                        .into_any_element(),
                    );
                    header.push(self.repo_chooser(cx).into_any_element());
                } else {
                    header.push(
                        self.segments(
                            "issue-filter",
                            &[(0u8, "All"), (1, "Assigned to me"), (2, "Unassigned")],
                            self.store.issue_filter,
                            cx,
                            |this, filter, _, cx| {
                                this.store.issue_filter = filter;
                                this.location.selected = None;
                                this.location.path.clear();
                                cx.notify();
                            },
                        )
                        .into_any_element(),
                    );
                }
                let (items, more, loading, error) = self.listed_items(&search);
                if let Some(error) = error {
                    rows.push(problem(&error).mx(px(8.)).into_any_element());
                }
                if items.is_empty() {
                    let text = if loading {
                        "Loading…"
                    } else if !search.is_empty() {
                        "Nothing matches."
                    } else if matches!(selection, Selection::Issues) {
                        "All caught up"
                    } else {
                        match self.location.pr_state {
                            PrState::Merged => "No merged pull requests",
                            PrState::Closed => "No closed pull requests",
                            PrState::All => "No pull requests",
                            PrState::Open if self.location.pr_repo.is_some() => {
                                "No open pull requests"
                            }
                            PrState::Open => "All caught up",
                        }
                    };
                    rows.push(muted(text).px(px(14.)).py(px(10.)).into_any_element());
                }
                let mut row = 0;
                let groups = self.gathered(items, |i| i.repo.clone());
                let issues = matches!(selection, Selection::Issues);
                if issues && self.settings.group_by_repo && groups.len() > 1 {
                    let names: Vec<_> = groups.iter().map(|(repo, _)| repo.clone()).collect();
                    let expand = names.iter().all(|repo| self.collapsed.contains(repo));
                    head_buttons.push(
                        self.button(
                            "fold-issues",
                            Btn::square(
                                if expand { "down" } else { "up" },
                                if expand {
                                    "Expand all repositories"
                                } else {
                                    "Collapse all repositories"
                                },
                            ),
                            cx,
                            move |this, _, _| {
                                for name in &names {
                                    if expand {
                                        this.collapsed.remove(name);
                                    } else {
                                        this.collapsed.insert(name.clone());
                                    }
                                }
                            },
                        )
                        .into_any_element(),
                    );
                }
                for (group, (repo, items)) in groups.into_iter().enumerate() {
                    if !repo.is_empty() {
                        let count = if issues
                            && search.is_empty()
                            && self.store.issue_filter == 0
                            && more
                        {
                            self.store.repo_named(&repo).map_or(items.len(), |r| {
                                r.open_issues.max(items.len() as i64) as usize
                            })
                        } else {
                            items.len()
                        };
                        rows.push(self.group_heading(group, &repo, count, cx));
                    }
                    if self.collapsed.contains(&repo) {
                        continue;
                    }
                    for item in items {
                        rows.push(self.item_row(("item", row), item, cx, false));
                        row += 1;
                    }
                }
                if more {
                    let key = match selection {
                        Selection::Pulls(filter) => self.history_key(filter),
                        _ => None,
                    };
                    let list = match selection {
                        Selection::Pulls(filter) => OpenList::Pulls(filter),
                        _ => OpenList::Issues,
                    };
                    rows.push(self.load_more_row(
                        "more",
                        cx,
                        move |this, _, cx| match &key {
                            Some(key) => this.load_older(key.clone(), cx),
                            None => this.load_more(list, cx),
                        },
                        loading,
                    ));
                }
            }
            Selection::Runs(filter) => {
                if let Some(error) = &self.store.runs_error {
                    rows.push(problem(error).mx(px(8.)).into_any_element());
                }
                let runs: Vec<Run> = self
                    .store
                    .runs
                    .iter()
                    .filter(|r| filter.includes(r) && r.matches(&search))
                    .cloned()
                    .collect();
                if runs.is_empty() {
                    rows.push(
                        muted(if self.refreshing {
                            "Loading…"
                        } else {
                            "No workflow runs."
                        })
                        .px(px(14.))
                        .py(px(10.))
                        .into_any_element(),
                    );
                }
                let mut row = 0;
                let groups = self.gathered(runs, |r| r.repo().to_string());
                for (group, (repo, runs)) in groups.into_iter().enumerate() {
                    if !repo.is_empty() {
                        rows.push(self.group_heading(group, &repo, runs.len(), cx));
                    }
                    if self.collapsed.contains(&repo) {
                        continue;
                    }
                    for run in runs {
                        rows.push(self.run_row(("run", row), run, cx, false));
                        row += 1;
                    }
                }
            }
            _ => {
                head_buttons.push(
                    self.button(
                        "read-all",
                        Btn::square("check", "Mark all as read").enabled(self.store.unread() > 0),
                        cx,
                        |this, _, _| {
                            this.confirm(
                                "Mark all as read",
                                "This applies to your whole GitHub inbox, including notifications hidden by \
                                 the current filter. It can’t be undone from PRimeRust.",
                                "Mark All as Read",
                                |this, cx| this.mark_all_read(cx),
                            )
                        },
                    )
                    .into_any_element(),
                );
                let unread = self.store.inbox.unread_only;
                let mode = self.segments(
                    "inbox-mode",
                    &[(false, "All"), (true, "Unread")],
                    unread,
                    cx,
                    |this, unread, _, cx| {
                        this.store.inbox.unread_only = unread;
                        this.settings.unread_only = unread;
                        this.save_settings();
                        this.store.inbox.pages = 1;
                        this.load_inbox(cx);
                    },
                );
                let reasons: Vec<AnyElement> = REASON_FILTERS
                    .iter()
                    .enumerate()
                    .map(|(index, reason)| {
                        self.menu_row(
                            ("reason", index),
                            self.store.inbox.reason == index,
                            reason.0,
                            cx,
                            move |this, _, _| {
                                this.store.inbox.reason = index;
                            },
                        )
                    })
                    .collect();
                let chosen = REASON_FILTERS[self.store.inbox.reason].0;
                let pick = self.drop_down("reasons", Btn::new(chosen).icon("chevron"), reasons, cx);
                header.push(
                    div()
                        .flex()
                        .gap(px(8.))
                        .child(mode)
                        .child(div().flex_1())
                        .child(pick)
                        .into_any_element(),
                );
                if let Some(error) = &self.store.inbox.error {
                    rows.push(problem(error).mx(px(8.)).into_any_element());
                }
                let notes = self.listed_notifications(&search);
                let mut options = vec![];
                for (index, label) in [
                    "Mark filtered as read",
                    "Mark filtered as done",
                    "Snooze filtered for 1 hour",
                ]
                .into_iter()
                .enumerate()
                {
                    let batch = notes.clone();
                    options.push(self.menu_row(("batch",index),false,label,cx,move|this,_,_|{
let batch=batch.clone();this.confirm(label,format!("Apply to all {} loaded matching threads, including collapsed groups?",batch.len()),"Apply",move |this,cx|this.batch(batch.clone(),index,cx));
}));
                }
                for (i, (id, (until, n))) in self.store.personal.snoozed.iter().enumerate() {
                    let id = id.clone();
                    options.push(self.menu_row(
                        ("wake", i),
                        false,
                        format!(
                            "Wake · {} · {}",
                            until.with_timezone(&chrono::Local).format("%a %H:%M"),
                            n.title
                        ),
                        cx,
                        move |this, _, cx| {
                            if let Some((date, _)) = this.store.personal.snoozed.get_mut(&id) {
                                *date = chrono::Utc::now();
                            }
                            this.wake_notes(cx)
                        },
                    ))
                }
                head_buttons.push(
                    self.drop_down("inbox-actions", Btn::new("Actions"), options, cx)
                        .into_any_element(),
                );
                if notes.is_empty() {
                    let text = if self.store.inbox.loading {
                        "Loading…"
                    } else {
                        "You’re all caught up."
                    };
                    rows.push(muted(text).px(px(14.)).py(px(10.)).into_any_element());
                }
                let mut row = 0;
                let groups = self.gathered(notes, |n| n.repo.clone());
                for (group, (repo, notes)) in groups.into_iter().enumerate() {
                    if !repo.is_empty() {
                        rows.push(self.group_heading(group, &repo, notes.len(), cx));
                    }
                    if self.collapsed.contains(&repo) {
                        continue;
                    }
                    for note in notes {
                        rows.push(self.inbox_row(row, note, cx));
                        row += 1;
                    }
                }
                if self.store.inbox.has_older || self.store.inbox.has_more_unread {
                    let busy = self.store.inbox.loading;
                    rows.push(self.load_more_row(
                        "older",
                        cx,
                        |this, _, cx| {
                            this.store.inbox.pages = this.store.inbox.pages.max(1) + 1;
                            this.load_inbox(cx);
                        },
                        busy,
                    ));
                }
            }
        }
        if matches!(selection, Selection::Pulls(_) | Selection::Issues) {
            let sorts = ["Recently Updated", "Repository", "Title"]
                .into_iter()
                .enumerate()
                .map(|(index, name)| {
                    self.menu_row(
                        ("sort", index),
                        usize::from(self.settings.list_sort) == index,
                        name,
                        cx,
                        move |this, _, _| {
                            this.settings.list_sort = index as u8;
                            this.save_settings();
                        },
                    )
                })
                .collect();
            head_buttons.push(
                self.drop_down("list-sort", Btn::square("list", "Sort"), sorts, cx)
                    .into_any_element(),
            );
        }
        let grouped = self.settings.group_by_repo;
        head_buttons.push(
            self.button(
                "group-by",
                Btn::square("folder", "Group by repository").on(grouped),
                cx,
                move |this, _, _| {
                    this.settings.group_by_repo = !grouped;
                    this.collapsed.clear();
                    this.save_settings();
                },
            )
            .into_any_element(),
        );
        // A list opens on its first row. Not the inbox, which that would mark read.
        if !matches!(selection, Selection::Inbox)
            && self.location.selected.is_none()
            && self.location.top().is_none()
        {
            if let Some(first) = self.listed_routes(cx).into_iter().next() {
                let entity = cx.entity();
                cx.defer(move |cx| {
                    entity.update(cx, |this, cx| {
                        if this.location.selected.is_none() && this.location.path.is_empty() {
                            this.location.selected = Some(first);
                            this.load_location(cx);
                            cx.notify();
                        }
                    })
                });
            }
        }
        card()
            .flex_none()
            .w(px(if matches!(selection, Selection::Issues) {
                390.
            } else {
                360.
            }))
            .child(
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(6.))
                    .h(px(46.))
                    .px(px(12.))
                    .child(div().flex_1().min_w_0().child(title(&selection.title())))
                    .children(head_buttons),
            )
            .child(
                div()
                    .flex()
                    .flex_col()
                    .flex_none()
                    .gap(px(8.))
                    .px(px(12.))
                    .pb(px(8.))
                    .border_b_1()
                    .border_color(rgba(t.line))
                    .child(Input::new(&self.fields.search))
                    .children(header),
            )
            .child(
                div()
                    .id(if matches!(selection, Selection::Issues) {
                        ("issues-list", self.store.issue_filter as usize)
                    } else {
                        ("list", 0)
                    })
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .gap(px(1.))
                    .pb(px(6.))
                    .overflow_y_scroll()
                    .children(rows),
            )
            .into_any_element()
    }

    /// Narrows a pull request list to one repository, which then shows all of its pull requests.
    fn repo_chooser(&mut self, cx: &mut Context<Self>) -> Div {
        let chosen = self.location.pr_repo.clone();
        let mut names: Vec<String> = self
            .store
            .repos
            .iter()
            .filter(|r| r.open_prs > 0)
            .chain(self.store.repos.iter().filter(|r| r.open_prs == 0))
            .map(|r| r.full_name.clone())
            .collect();
        for item in self.store.pulls.values().flat_map(|p| &p.items) {
            if !names.contains(&item.repo) {
                names.push(item.repo.clone());
            }
        }
        let pick = |repo: Option<String>| {
            move |this: &mut Main, _: &mut Window, cx: &mut Context<Main>| {
                let mut location = this.location.clone();
                location.pr_repo = repo.clone();
                location.selected = None;
                location.path.clear();
                this.go(location, cx);
            }
        };
        let mut rows = vec![self.menu_row(
            "all-repos",
            chosen.is_none(),
            "All Repositories",
            cx,
            pick(None),
        )];
        for (index, name) in names.into_iter().take(100).enumerate() {
            let on = chosen.as_deref() == Some(&name);
            rows.push(self.menu_row(
                ("repo-choice", index),
                on,
                name.clone(),
                cx,
                pick(Some(name)),
            ));
        }
        let text = chosen.unwrap_or_else(|| "All Repositories".into());
        div()
            .flex()
            .child(self.drop_down("pr-repo", Btn::new(text).icon("folder"), rows, cx))
    }
}
