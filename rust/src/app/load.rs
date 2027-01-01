//! Moving around, reading what is shown, and the changes made on GitHub.

use super::state::Scope;
use super::state::*;
use super::Main;
use crate::github::{Client, Error};
use crate::model::*;
use gpui_kit::*;
use std::sync::Arc;

const LIST_PAGES: usize = 10;

impl Main {
    /// Runs `work` off the main thread and hands its answer back, unless the session ended meanwhile.
    pub fn fetch<T: Send + 'static>(
        &mut self,
        cx: &mut Context<Self>,
        work: impl FnOnce(&Client) -> Result<T, Error> + Send + 'static,
        done: impl FnOnce(&mut Self, Result<T, String>, &mut Context<Self>) + 'static,
    ) {
        let Some(client) = self.client.clone() else {
            return;
        };
        let generation = self.generation;
        cx.spawn(async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { work(&client) })
                .await;
            let _ = this.update(cx, |this, cx| {
                if this.generation != generation {
                    return;
                }
                if matches!(result, Err(Error::Unauthorized)) {
                    this.sign_out(Some(
                        "Your GitHub connection expired. Sign in again.".into(),
                    ));
                } else {
                    done(this, result.map_err(|e| e.to_string()), cx);
                }
                cx.notify();
            });
        })
        .detach();
    }

    /// A change on GitHub: what it says when done, and what to read again.
    pub fn write(
        &mut self,
        cx: &mut Context<Self>,
        success: &str,
        work: impl FnOnce(&Client) -> Result<(), Error> + Send + 'static,
        then: impl FnOnce(&mut Self, &mut Context<Self>) + 'static,
    ) {
        if self.demo {
            self.toast("Changes are turned off in demo mode.", cx);
            return;
        }
        if self.writing {
            return;
        }
        self.writing = true;
        let success = success.to_string();
        self.fetch(cx, work, move |this, result, cx| {
            this.writing = false;
            match result {
                Ok(()) => {
                    this.sheet = None;
                    if !success.is_empty() {
                        this.toast(&success, cx);
                    }
                    then(this, cx);
                }
                Err(message) => match &mut this.sheet {
                    Some(sheet) => sheet.error = Some(message),
                    None => this.banner = Some(message),
                },
            }
        });
        cx.notify();
    }

    pub fn toast(&mut self, message: &str, cx: &mut Context<Self>) {
        self.toast_count += 1;
        let number = self.toast_count;
        self.toast = Some(message.into());
        cx.spawn(async move |this, cx| {
            cx.background_executor()
                .timer(std::time::Duration::from_secs(4))
                .await;
            let _ = this.update(cx, |this, cx| {
                if this.toast_count == number {
                    this.toast = None;
                    cx.notify();
                }
            });
        })
        .detach();
        cx.notify();
    }

    // Navigation

    /// Changes where the window is, remembering where it was.
    pub fn go(&mut self, location: Location, cx: &mut Context<Self>) {
        if self.location.same(&location) {
            self.location = location;
        } else {
            self.back
                .push(std::mem::replace(&mut self.location, location));
            if self.back.len() > 100 {
                self.back.remove(0);
            }
            self.forward.clear();
        }
        self.arrived(cx);
    }

    fn arrived(&mut self, cx: &mut Context<Self>) {
        self.last_area
            .retain(|l| l.0 != self.location.selection.area());
        self.last_area.push((
            self.location.selection.area(),
            self.location.selection.clone(),
        ));
        self.menu = None;
        self.diff.leave();
        if self.location.top().is_none() {
            self.expanded = false;
        }
        self.load_location(cx);
        self.save_workspace();
        cx.notify();
    }

    pub fn show(&mut self, selection: Selection, cx: &mut Context<Self>) {
        self.search_reset = true;
        self.go(Location::page(selection), cx);
    }

    pub fn show_area(&mut self, area: Area, cx: &mut Context<Self>) {
        let last = self
            .last_area
            .iter()
            .find(|l| l.0 == area)
            .map(|l| l.1.clone());
        let first = match area {
            Area::Repos => Selection::Overview,
            Area::Pulls => Selection::Pulls(PrFilter::ALL[0]),
            Area::Issues => Selection::Issues,
            Area::Actions => Selection::Runs(RunFilter::All),
            Area::Projects => Selection::Projects,
            Area::Inbox => Selection::Inbox,
        };
        self.show(last.unwrap_or(first), cx);
    }

    /// Repositories come first: once they are read, a window still on its start page opens one,
    /// the first pinned or else the first listed.
    pub fn land(&mut self, cx: &mut Context<Self>) {
        if self.landed || !self.signed_in || self.store.repos.is_empty() {
            return;
        }
        self.landed = true;
        if self.location.selection != Selection::Overview || self.location.top().is_some() {
            return;
        }
        let pinned = self.settings.pinned.iter();
        let first = pinned
            .filter(|p| self.store.repo_named(p).is_some())
            .chain(self.store.repos.iter().map(|r| &r.full_name))
            .next()
            .cloned();
        if let Some(name) = first {
            self.location = Location::page(Selection::Repo(name));
            let entity = cx.entity();
            cx.defer(move |cx| entity.update(cx, |this, cx| this.arrived(cx)));
        }
    }

    /// Picks a row of the list column.
    pub fn select(&mut self, route: Route, cx: &mut Context<Self>) {
        let mut location = self.location.clone();
        location.selected = Some(route);
        location.path.clear();
        self.go(location, cx);
    }

    /// Drills down on top of what is shown.
    pub fn open(&mut self, route: Route, cx: &mut Context<Self>) {
        let mut location = self.location.clone();
        if matches!(route, Route::Repo(_)) {
            location.repo_tab = RepoTab::Code;
        }
        location.path.push(route);
        self.go(location, cx);
    }

    pub fn open_repo(&mut self, name: &str, tab: RepoTab, cx: &mut Context<Self>) {
        let mut location = Location::page(Selection::Repo(name.into()));
        location.repo_tab = tab;
        self.search_reset = true;
        self.go(location, cx);
    }

    pub fn go_back(&mut self, cx: &mut Context<Self>) {
        if let Some(previous) = self.back.pop() {
            self.forward
                .push(std::mem::replace(&mut self.location, previous));
            self.search_reset = true;
            self.arrived(cx);
        }
    }

    pub fn go_forward(&mut self, cx: &mut Context<Self>) {
        if let Some(next) = self.forward.pop() {
            self.back.push(std::mem::replace(&mut self.location, next));
            self.search_reset = true;
            self.arrived(cx);
        }
    }

    // Reading what is shown

    /// Reads whatever the window is on and hasn't got yet.
    pub fn load_location(&mut self, cx: &mut Context<Self>) {
        match self.location.selection.clone() {
            Selection::Repo(name) => self.load_repo_tab(&name, false, cx),
            Selection::Project(id) => self.load_project(&id, false, cx),
            Selection::Pulls(filter) => {
                if let Some(key) = self.history_key(filter) {
                    self.load_history(key, false, cx);
                }
            }
            Selection::Inbox => self.load_inbox(cx),
            _ => {}
        }
        match self.location.top().cloned() {
            Some(Route::Item(item)) => self.load_detail(&item.id, false, cx),
            Some(Route::Run(run)) => self.load_run(&run, false, cx),
            Some(Route::Code(location)) => self.load_code(&location, false, cx),
            Some(Route::Repo(name)) => self.load_repo_tab(&name, false, cx),
            Some(Route::Notification(note)) => self.open_notification(*note, cx),
            Some(Route::Commit(repo, sha)) => self.load_commit(&repo, &sha, false, cx),
            Some(Route::Discussion(..)) => {}
            None => {}
        }
    }

    /// ⌘R: read everything on show again.
    pub fn reload(&mut self, cx: &mut Context<Self>) {
        self.refresh(true, cx);
        self.forget();
        match self.location.selection.clone() {
            Selection::Repo(name) => self.load_repo_tab(&name, true, cx),
            Selection::Project(id) => self.load_project(&id, true, cx),
            Selection::Pulls(filter) => {
                if let Some(key) = self.history_key(filter) {
                    self.load_history(key, true, cx);
                }
            }
            _ => {}
        }
        match self.location.top().cloned() {
            Some(Route::Item(item)) => self.load_detail(&item.id, true, cx),
            Some(Route::Run(run)) => self.load_run(&run, true, cx),
            Some(Route::Code(location)) => self.load_code(&location, true, cx),
            Some(Route::Repo(name)) => self.load_repo_tab(&name, true, cx),
            Some(Route::Commit(repo, sha)) => self.load_commit(&repo, &sha, true, cx),
            Some(Route::Discussion(..)) => {}
            _ => {}
        }
    }

    pub fn load_detail(&mut self, id: &str, again: bool, cx: &mut Context<Self>) {
        let depth = self.store.depth.get(id).copied().unwrap_or_default();
        let entry = self.store.details.entry(id.to_string()).or_default();
        if entry.loading || (entry.value.is_some() && !again) || self.client.is_none() {
            return;
        }
        entry.loading = true;
        let known = entry.value.as_ref().map(|d| d.item.clone());
        let listed = self.store.commits.contains_key(&format!("pr:{id}"));
        if let (true, true, Some(item)) = (again, listed, known) {
            self.load_pull_commits(&item, true, cx);
        }
        let (id, key) = (id.to_string(), id.to_string());
        self.fetch(
            cx,
            move |c| c.detail(&id, depth),
            move |this, result, cx| {
                if let Ok(detail) = &result {
                    this.diff.opened(detail);
                    this.replace_item(&detail.item);
                }
                this.store.details.entry(key).or_default().finish(result);
                cx.notify();
            },
        );
    }

    pub fn history_branch(&self, repo: &str) -> String {
        self.store
            .picked_branch
            .get(repo)
            .cloned()
            .or_else(|| self.store.repo_or_stub(repo).default_branch)
            .unwrap_or_else(|| "HEAD".into())
    }

    pub fn load_history_of(
        &mut self,
        repo: &str,
        branch: &str,
        again: bool,
        cx: &mut Context<Self>,
    ) {
        let key = format!("repo:{repo}:{branch}");
        let pages = self.store.commit_pages.get(&key).copied().unwrap_or(1);
        let (repo, branch) = (repo.to_string(), branch.to_string());
        self.load_commits(key, again, cx, move |c| c.history(&repo, &branch, pages));
    }

    pub fn load_pull_commits(&mut self, item: &WorkItem, again: bool, cx: &mut Context<Self>) {
        let (key, item) = (format!("pr:{}", item.id), item.clone());
        self.load_commits(key, again, cx, move |c| c.pull_commits(&item));
    }

    fn load_commits(
        &mut self,
        key: String,
        again: bool,
        cx: &mut Context<Self>,
        read: impl FnOnce(&Client) -> Result<Vec<Commit>, Error> + Send + 'static,
    ) {
        if self.client.is_none() {
            return;
        }
        let entry = self.store.commits.entry(key.clone()).or_default();
        if entry.loading || (entry.value.is_some() && !again) {
            return;
        }
        entry.loading = true;
        self.fetch(cx, read, move |this, result, _| {
            this.store.commits.entry(key).or_default().finish(result)
        });
    }

    pub fn load_commit(&mut self, repo: &str, sha: &str, again: bool, cx: &mut Context<Self>) {
        if self.client.is_none() {
            return;
        }
        let key = format!("{repo}:{sha}");
        let entry = self.store.commit.entry(key.clone()).or_default();
        if entry.loading || (entry.value.is_some() && !again) {
            return;
        }
        entry.loading = true;
        let (repo, sha) = (repo.to_string(), sha.to_string());
        self.fetch(
            cx,
            move |c| c.commit_detail(&repo, &sha),
            move |this, result, _| this.store.commit.entry(key).or_default().finish(result),
        );
    }

    /// Reads more of a long pull request.
    pub fn load_deeper(
        &mut self,
        id: &str,
        deeper: impl FnOnce(&mut Depth),
        cx: &mut Context<Self>,
    ) {
        deeper(self.store.depth.entry(id.to_string()).or_default());
        self.load_detail(id, true, cx);
    }

    /// Keeps the lists in step with an item that was just read.
    pub fn replace_item(&mut self, fresh: &WorkItem) {
        let lists = self
            .store
            .pulls
            .values_mut()
            .map(|p| &mut p.items)
            .chain([&mut self.store.issues.items]);
        for list in lists {
            for item in list.iter_mut().filter(|i| i.id == fresh.id) {
                *item = fresh.clone();
            }
        }
    }

    pub fn load_inbox(&mut self, cx: &mut Context<Self>) {
        if self.store.inbox.loading || self.client.is_none() {
            return;
        }
        self.store.inbox.loading = true;
        let pages = self.store.inbox.pages.max(1);
        let all = !self.store.inbox.unread_only;
        self.fetch(
            cx,
            move |c| c.notifications(all, pages),
            move |this, result, _| {
                this.store.inbox.loading = false;
                match result {
                    Ok((items, more)) => this.receive_notifications(items, more, all),
                    Err(message) => this.store.inbox.error = Some(message),
                }
            },
        );
    }

    fn receive_notifications(&mut self, items: Vec<Notification>, more: bool, all: bool) {
        let announce: Vec<Notification> =
            if self.store.inbox.fetched_at.is_some() && self.settings.notifications {
                let since = self.store.inbox.fetched_at;
                items
                    .iter()
                    .filter(|n| {
                        !self.store.personal.snoozed.contains_key(&n.id)
                            && n.unread
                            && n.alertable()
                            && n.updated_at > since
                    })
                    .take(3)
                    .cloned()
                    .collect()
            } else {
                Vec::new()
            };
        let newest = items.iter().filter_map(|n| n.updated_at).max();
        let inbox = &mut self.store.inbox;
        inbox.fetched_at = inbox.fetched_at.max(newest);
        inbox.items = items;
        inbox.has_older = more && all;
        inbox.has_more_unread = more && !all;
        inbox.loaded = true;
        inbox.error = None;
        for note in announce {
            if let Some(url) = note.web_url() {
                self.announce(&note.reason_name(), &note.reference(), &note.title, &url);
            }
        }
    }

    pub fn open_notification(&mut self, note: Notification, cx: &mut Context<Self>) {
        if note.unread {
            self.mark_read(&note.id, cx);
        }
        let (Some(kind), Some(number)) = (note.kind(), note.number()) else {
            return;
        };
        if let Some(known) = self
            .store
            .loaded_items()
            .into_iter()
            .find(|i| i.repo == note.repo && i.number == number)
        {
            return self.replace_top(Route::Item(Box::new(known)), cx);
        }
        let repo = note.repo.clone();
        let key = note.id.clone();
        self.fetch(
            cx,
            move |c| c.item(kind, number, &repo),
            move |this, result, cx| {
                // Only if the notification is still what is asked for.
                if !matches!(this.location.top(), Some(Route::Notification(n)) if n.id == key) {
                    return;
                }
                match result {
                    Ok(item) => this.replace_top(Route::Item(Box::new(item)), cx),
                    Err(message) => this.banner = Some(message),
                }
            },
        );
    }

    fn replace_top(&mut self, route: Route, cx: &mut Context<Self>) {
        match self.location.path.last_mut() {
            Some(top) => *top = route,
            None => self.location.selected = Some(route),
        }
        self.load_location(cx);
        cx.notify();
    }

    pub fn mark_read(&mut self, id: &str, cx: &mut Context<Self>) {
        for note in self.store.inbox.items.iter_mut().filter(|n| n.id == id) {
            note.unread = false;
        }
        if !self.demo {
            let id = id.to_string();
            self.fetch(
                cx,
                move |c| c.mark_read(&id),
                |this, result, _| {
                    if let Err(message) = result {
                        this.banner = Some(message);
                    }
                },
            );
        }
    }

    pub fn mark_done(&mut self, id: &str, cx: &mut Context<Self>) {
        self.store.inbox.items.retain(|n| n.id != id);
        if !self.demo {
            let id = id.to_string();
            self.fetch(
                cx,
                move |c| c.mark_done(&id),
                |this, result, _| {
                    if let Err(message) = result {
                        this.banner = Some(message);
                    }
                },
            );
        }
    }

    pub fn mark_all_read(&mut self, cx: &mut Context<Self>) {
        let up_to = self.store.inbox.fetched_at.unwrap_or_else(chrono::Utc::now);
        self.store
            .inbox
            .items
            .iter_mut()
            .for_each(|n| n.unread = false);
        if !self.demo {
            self.fetch(
                cx,
                move |c| c.mark_all_read(up_to),
                |this, result, _| {
                    if let Err(message) = result {
                        this.banner = Some(message);
                    }
                },
            );
        }
    }

    pub fn pages_wanted(&self, list: OpenList) -> usize {
        self.store.list_pages.get(&list).copied().unwrap_or(1)
    }

    pub fn history_key(&self, filter: PrFilter) -> Option<HistoryKey> {
        let state = self.location.pr_state;
        let scope = match &self.location.pr_repo {
            Some(repo) => Scope::Repo(repo.clone()),
            None if state == PrState::Open => return None,
            None => Scope::Filter(filter),
        };
        Some(HistoryKey {
            scope,
            state,
            filters: ItemFilters::default(),
        })
    }

    /// The search behind a repository tab, unless it shows the plain open list.
    pub fn repo_list_key(&self, repo: &str, issues: bool) -> Option<HistoryKey> {
        let choice = self
            .repo_lists
            .get(&(repo.to_string(), issues))
            .cloned()
            .unwrap_or_default();
        if choice.state == PrState::Open && choice.filters.is_empty() {
            return None;
        }
        let scope = if issues {
            Scope::RepoIssues(repo.into())
        } else {
            Scope::Repo(repo.into())
        };
        Some(HistoryKey {
            scope,
            state: choice.state,
            filters: choice.filters,
        })
    }

    /// Merged, closed and all pull requests, or one repository's.
    pub fn load_history(&mut self, key: HistoryKey, again: bool, cx: &mut Context<Self>) {
        if self.demo {
            let found = crate::demo::history(&key);
            for item in &found.items {
                self.store
                    .details
                    .entry(item.id.clone())
                    .or_insert_with(|| Load::ready(crate::demo::detail(item)));
            }
            self.store.history.insert(key, Load::ready(found));
            return;
        }
        let pages = self.store.history_pages.get(&key).copied().unwrap_or(1);
        let entry = self.store.history.entry(key.clone()).or_default();
        if entry.loading || (entry.value.is_some() && !again) || self.client.is_none() {
            return;
        }
        entry.loading = true;
        let login = self
            .store
            .viewer
            .as_ref()
            .map(|v| v.login.clone())
            .unwrap_or_default();
        let queries = key.queries(&login);
        self.fetch(
            cx,
            move |c| {
                let mut all = ItemPages::default();
                for query in queries {
                    let found = c.search(&query, pages)?;
                    all.total += found.total;
                    all.has_more |= found.has_more;
                    all.append(found.items);
                }
                all.items.sort_by_key(|i| std::cmp::Reverse(i.updated_at));
                Ok(all)
            },
            move |this, result, _| this.store.history.entry(key).or_default().finish(result),
        );
    }

    pub fn load_older(&mut self, key: HistoryKey, cx: &mut Context<Self>) {
        let pages = self.store.history_pages.entry(key.clone()).or_insert(1);
        if *pages >= LIST_PAGES {
            return;
        }
        *pages += 1;
        self.load_history(key, true, cx);
    }

    pub fn load_more(&mut self, list: OpenList, cx: &mut Context<Self>) {
        let pages = self.pages_wanted(list);
        if pages >= LIST_PAGES && !matches!(list, OpenList::Issues) {
            return;
        }
        self.store.list_pages.insert(list, pages + 1);
        self.refresh(false, cx);
    }

    fn load_open_items(&mut self, name: &str, again: bool, cx: &mut Context<Self>) {
        let counts = self.store.open_counts(name);
        let data = self.store.repo.entry(name.into()).or_default();
        let current = data.items.value.as_ref().is_some_and(|(prs, issues)| {
            counts == Some((prs.total, issues.total)) && data.items.error.is_none()
        });
        if self.client.is_none() || (!again && (data.items.loading || current)) {
            return;
        }
        data.items.loading = true;
        data.items_revision += 1;
        let revision = data.items_revision;
        let (prs, issues) = (data.pr_pages.max(1), data.issue_pages.max(1));
        let key = name.to_string();
        let repo = key.clone();
        self.fetch(
            cx,
            move |c| c.repo_items(&repo, prs, issues),
            move |this, result, _| this.store.finish_repo_items(&key, revision, result),
        );
    }

    /// A write can happen from a detail view, even with a filtered repository tab underneath.
    pub fn repo_items_changed(&mut self, name: &str, cx: &mut Context<Self>) {
        self.store.history.retain(|key, _| {
            !matches!(&key.scope, Scope::Repo(repo) | Scope::RepoIssues(repo) if repo == name)
        });
        self.load_open_items(name, true, cx);
        let tab = self.location.repo_tab;
        if matches!(tab, RepoTab::Issues | RepoTab::PullRequests) {
            if let Some(key) = self.repo_list_key(name, tab == RepoTab::Issues) {
                self.load_history(key, true, cx);
            }
        }
    }

    pub fn load_repo_tab(&mut self, name: &str, again: bool, cx: &mut Context<Self>) {
        if self.client.is_none() {
            return;
        }
        let tab = self.location.repo_tab;
        let name = name.to_string();
        // Each part is read once, and again only when asked to.
        macro_rules! load {
            ($field:ident, $work:expr) => {{
                let data = self.store.repo.entry(name.clone()).or_default();
                if !data.$field.loading && (data.$field.value.is_none() || again) {
                    data.$field.loading = true;
                    let (key, repo) = (name.clone(), name.clone());
                    self.fetch(
                        cx,
                        move |c| $work(c, &repo),
                        move |this, result, _| {
                            this.store
                                .repo
                                .entry(key)
                                .or_default()
                                .$field
                                .finish(result)
                        },
                    );
                }
            }};
        }
        // Plain open lists already retrieve both totals. Other tabs may need a
        // separate lookup for a repository opened by URL or search.
        let open_list = matches!(tab, RepoTab::PullRequests | RepoTab::Issues)
            && self.repo_list_key(&name, tab == RepoTab::Issues).is_none();
        if !open_list && self.store.repo_named(&name).is_none() {
            if self
                .store
                .repo
                .get(&name)
                .is_some_and(|data| data.items.value.is_some())
            {
                if again {
                    self.load_open_items(&name, true, cx);
                }
            } else {
                load!(counts, |c: &Client, repo: &str| c.repository_counts(repo));
            }
        }
        match tab {
            RepoTab::Code => {
                let repo = self.store.repo_or_stub(&name);
                let mut location = CodeLocation::root(repo);
                if let Some(branch) = self.store.picked_branch.get(&name) {
                    location.branch = branch.clone();
                }
                self.load_code(&location, again, cx);
            }
            RepoTab::Commits => {
                let branch = self.history_branch(&name);
                self.load_history_of(&name, &branch, again, cx);
            }
            RepoTab::PullRequests | RepoTab::Issues => {
                if let Some(key) = self.repo_list_key(&name, tab == RepoTab::Issues) {
                    return self.load_history(key, again, cx);
                }
                self.load_open_items(&name, again, cx);
            }
            RepoTab::Actions => {
                load!(workflows, |c: &Client, repo: &str| c.workflows(repo));
                load!(runs, |c: &Client, repo: &str| c.runs(repo, 30));
            }
            // These read what they show when they draw it.
            RepoTab::Discussions | RepoTab::Security | RepoTab::Branches | RepoTab::Settings => {}
            RepoTab::Releases => {
                load!(releases, |c: &Client, repo: &str| c.releases(repo));
                load!(builds, |c: &Client, repo: &str| c.builds(repo));
            }
        }
    }

    pub fn load_branches(&mut self, name: &str, cx: &mut Context<Self>) {
        let data = self.store.repo.entry(name.to_string()).or_default();
        if data.branches.loading || self.client.is_none() {
            return;
        }
        data.branches.loading = true;
        let (key, repo) = (name.to_string(), name.to_string());
        self.fetch(
            cx,
            move |c| c.branches(&repo),
            move |this, result, cx| {
                this.store
                    .repo
                    .entry(key.clone())
                    .or_default()
                    .branches
                    .finish(result);
                this.branches_arrived(&key, cx);
            },
        );
    }

    pub fn load_code(&mut self, location: &CodeLocation, again: bool, cx: &mut Context<Self>) {
        if self.client.is_none() {
            return;
        }
        let key = location.key();
        let location = location.clone();
        if !location.directory {
            let entry = self.store.files.entry(key.clone()).or_default();
            if entry.loading || (entry.value.is_some() && !again) {
                return;
            }
            entry.loading = true;
            self.fetch(
                cx,
                move |c| c.file(&location),
                move |this, result, _| this.store.files.entry(key).or_default().finish(result),
            );
            return;
        }
        let entry = self.store.listings.entry(key.clone()).or_default();
        if entry.loading || (entry.value.is_some() && !again) {
            return;
        }
        entry.loading = true;
        let asked = location.clone();
        self.fetch(
            cx,
            move |c| c.folder(&asked),
            move |this, result, cx| {
                let listing = result.as_ref().ok().cloned();
                this.store
                    .listings
                    .entry(key.clone())
                    .or_default()
                    .finish(result);
                if let Some(listing) = listing {
                    this.load_listing_extras(location, listing, cx);
                }
            },
        );
    }

    /// Each entry's last commit and the folder's README arrive after the names.
    fn load_listing_extras(
        &mut self,
        location: CodeLocation,
        listing: Listing,
        cx: &mut Context<Self>,
    ) {
        let key = location.key();
        let paths: Vec<String> = listing
            .entries
            .iter()
            .take(200)
            .map(|e| e.path.clone())
            .collect();
        let readme = listing
            .readme_entry()
            .map(|e| location.child(&e.path, false));
        let repo = location.repo.full_name.clone();
        let head = listing.head.clone();
        self.fetch(
            cx,
            move |c| {
                let text = readme.and_then(|r| c.file(&r).ok()).and_then(|f| f.text);
                let mut commits = std::collections::HashMap::new();
                for batch in paths.chunks(20) {
                    match c.last_commits(batch, &repo, &head) {
                        Ok(found) => commits.extend(found),
                        Err(_) => break,
                    }
                }
                Ok((text, commits))
            },
            move |this, result, _| {
                if let (Ok((readme, commits)), Some(value)) = (
                    result,
                    this.store
                        .listings
                        .get_mut(&key)
                        .and_then(|l| l.value.as_mut()),
                ) {
                    value.readme = readme;
                    value.commits = commits;
                }
            },
        );
    }

    pub fn load_run(&mut self, run: &Run, again: bool, cx: &mut Context<Self>) {
        if self.client.is_none() {
            return;
        }
        let data = self.store.run_data.entry(run.id).or_default();
        if data.jobs.loading
            || (data.jobs.value.is_some()
                && !again
                && !data.run.as_ref().is_some_and(|r| r.state().active()))
        {
            return;
        }
        data.jobs.loading = true;
        data.artifacts.loading = true;
        // The log being read stays on show while it is read again.
        let open = data.open_job;
        data.logs.retain(|job, _| Some(*job) == open);
        let (id, repo) = (run.id, run.repo().to_string());
        self.fetch(
            cx,
            move |c| {
                let fresh = c.run(id, &repo)?;
                let jobs = c.jobs(id, &repo)?;
                let artifacts = c.artifacts(id, &repo).map_err(|e| e.to_string());
                Ok((fresh, jobs, artifacts))
            },
            move |this, result, cx| {
                let data = this.store.run_data.entry(id).or_default();
                match result {
                    Ok((fresh, jobs, artifacts)) => {
                        data.jobs.finish(Ok(jobs));
                        data.artifacts.finish(artifacts);
                        for run in this.store.runs.iter_mut().filter(|r| r.id == fresh.id) {
                            *run = fresh.clone();
                        }
                        let active = fresh.state().active();
                        data.run = Some(fresh.clone());
                        if let Some(job) = data.open_job {
                            this.fetch_log(&fresh, job, cx);
                        }
                        // A run that is under way is watched while it is on show.
                        if active {
                            this.watch_run(fresh, cx);
                        }
                    }
                    Err(message) => {
                        data.jobs.finish(Err(message));
                        data.artifacts.loading = false;
                    }
                }
            },
        );
    }

    fn watch_run(&mut self, run: Run, cx: &mut Context<Self>) {
        let generation = self.generation;
        cx.spawn(async move |this, cx| {
            cx.background_executor()
                .timer(std::time::Duration::from_secs(10))
                .await;
            let _ = this.update(cx, |this, cx| {
                let shown = matches!(this.location.top(), Some(Route::Run(r)) if r.id == run.id);
                if this.generation == generation && shown {
                    this.load_run(&run, true, cx);
                }
            });
        })
        .detach();
    }

    pub fn toggle_job(&mut self, run: &Run, job: i64, cx: &mut Context<Self>) {
        let data = self.store.run_data.entry(run.id).or_default();
        data.open_job = (data.open_job != Some(job)).then_some(job);
        if data.open_job.is_none()
            || data
                .logs
                .get(&job)
                .is_some_and(|l| l.loading || l.value.is_some())
        {
            return;
        }
        self.fetch_log(run, job, cx);
    }

    fn fetch_log(&mut self, run: &Run, job: i64, cx: &mut Context<Self>) {
        let data = self.store.run_data.entry(run.id).or_default();
        data.logs.entry(job).or_default().loading = true;
        let (id, repo) = (run.id, run.repo().to_string());
        self.fetch(
            cx,
            move |c| c.job_log(job, &repo),
            move |this, result, _| {
                this.store
                    .run_data
                    .entry(id)
                    .or_default()
                    .logs
                    .entry(job)
                    .or_default()
                    .finish(result);
            },
        );
    }

    pub fn download_artifact(&mut self, artifact: Artifact, repo: &str, cx: &mut Context<Self>) {
        if self.demo {
            return self.toast("Downloads are turned off in demo mode.", cx);
        }
        self.toast(&format!("Downloading {}…", artifact.name), cx);
        let repo = repo.to_string();
        let folder = crate::persist::home().join("Downloads");
        self.fetch(
            cx,
            move |c| c.download_artifact(&artifact, &repo, &folder),
            |this, result, cx| match result {
                Ok(path) => {
                    let _ = std::process::Command::new("/usr/bin/open")
                        .arg("-R")
                        .arg(&path)
                        .spawn();
                    this.toast(
                        &format!(
                            "Saved {}",
                            path.file_name().unwrap_or_default().to_string_lossy()
                        ),
                        cx,
                    );
                }
                Err(message) => this.banner = Some(message),
            },
        );
    }

    pub fn load_project(&mut self, id: &str, again: bool, cx: &mut Context<Self>) {
        if self.client.is_none() {
            return;
        }
        let entry = self.store.boards.entry(id.to_string()).or_default();
        if !entry.loading && (entry.value.is_none() || again) {
            entry.loading = true;
            let (key, id) = (id.to_string(), id.to_string());
            self.fetch(
                cx,
                move |c| c.board(&id),
                move |this, result, _| this.store.boards.entry(key).or_default().finish(result),
            );
        }
        let entry = self.store.project_info.entry(id.to_string()).or_default();
        if !entry.loading && (entry.value.is_none() || again) {
            entry.loading = true;
            let (key, id) = (id.to_string(), id.to_string());
            self.fetch(
                cx,
                move |c| c.project_info(&id),
                move |this, result, _| {
                    this.store
                        .project_info
                        .entry(key)
                        .or_default()
                        .finish(result)
                },
            );
        }
    }

    /// Moves a card to another status, at once on screen and then on GitHub.
    pub fn move_card(
        &mut self,
        project: &str,
        card: &str,
        option: Option<String>,
        cx: &mut Context<Self>,
    ) {
        let Some(board) = self
            .store
            .boards
            .get_mut(project)
            .and_then(|b| b.value.as_mut())
        else {
            return;
        };
        let Some(field) = board.status_field.clone() else {
            return;
        };
        let project_id = board.project_id.clone();
        let Some(moved) = board.cards.iter_mut().find(|c| c.id == card) else {
            return;
        };
        if moved.status == option {
            return;
        }
        let before = std::mem::replace(&mut moved.status, option.clone());
        cx.notify();
        if self.demo {
            return;
        }
        let (project, card) = (project.to_string(), card.to_string());
        let asked = card.clone();
        self.fetch(
            cx,
            move |c| c.move_card(&asked, &project_id, &field, option.as_deref()),
            move |this, result, _| {
                let Err(message) = result else { return };
                this.banner = Some(message);
                if let Some(board) = this
                    .store
                    .boards
                    .get_mut(&project)
                    .and_then(|b| b.value.as_mut())
                {
                    if let Some(moved) = board.cards.iter_mut().find(|c| c.id == card) {
                        moved.status = before;
                    }
                }
            },
        );
    }

    /// Ticks a changed file off, or back on.
    pub fn set_viewed(&mut self, item_id: &str, path: &str, viewed: bool, cx: &mut Context<Self>) {
        let state = if viewed { "VIEWED" } else { "UNVIEWED" };
        if let Some(map) = self
            .store
            .details
            .get_mut(item_id)
            .and_then(|d| d.value.as_mut())
            .and_then(|d| d.viewed.as_mut())
        {
            map.insert(path.into(), state.into());
        }
        cx.notify();
        if self.demo {
            return;
        }
        let (id, path) = (item_id.to_string(), path.to_string());
        let key = id.clone();
        self.fetch(
            cx,
            move |c| c.set_viewed(viewed, &path, &id),
            move |this, result, cx| {
                if let Err(message) = result {
                    this.banner = Some(message);
                    this.load_detail(&key, true, cx);
                }
            },
        );
    }

    pub fn picture(&mut self, login: &str, cx: &mut Context<Self>) -> Option<Arc<Image>> {
        match self.pictures.get(login) {
            Some(Picture::Ready(image)) => return Some(image.clone()),
            Some(_) => return None,
            None => {}
        }
        // Demo names are invented, so their pictures are not asked for.
        if self.demo || !is_repository_name(&format!("{login}/x")) {
            return None;
        }
        self.pictures.insert(login.into(), Picture::Loading);
        let login = login.to_string();
        cx.spawn(async move |this, cx| {
            let url = crate::github::picture_url(&login).unwrap_or_else(|| {
                format!("https://{}/{login}.png?size=64", crate::github::web_host())
            });
            let found = cx
                .background_executor()
                .spawn(async move { crate::github_picture(&url) })
                .await;
            let _ = this.update(cx, |this, cx| {
                this.pictures.insert(
                    login,
                    found.map_or(Picture::Missing, |i| Picture::Ready(Arc::new(i))),
                );
                cx.notify();
            });
        })
        .detach();
        None
    }
}
