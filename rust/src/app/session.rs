//! Signing in and out, remembering the connection, and keeping the lists fresh.

use super::{Main, SignIn};
use crate::github::{signin, Client, Credential, Error};
use crate::model::*;
use crate::persist::{self, Snapshot, Workspace};
use crate::rate::Resource;
use chrono::Utc;
use gpui_kit::*;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

struct Refreshed {
    viewer: Option<Viewer>,
    pulls: Vec<(PrFilter, ItemPages)>,
}

/// The first failure is the one to show; a rate limit wins, since what was refused is owed.
fn run_queries(
    client: &Client,
    login: &str,
    pages: &[(PrFilter, usize)],
) -> Result<Vec<(PrFilter, ItemPages)>, Error> {
    std::thread::scope(|scope| {
        let pulls: Vec<_> = pages
            .iter()
            .map(|&(filter, pages)| {
                let query = filter.queries(login, PrState::Open).remove(0);
                (filter, scope.spawn(move || client.search(&query, pages)))
            })
            .collect();
        let mut result = Vec::new();
        for (filter, task) in pulls {
            let found = task
                .join()
                .map_err(|_| Error::Api("The search stopped unexpectedly.".into()))??;
            result.push((filter, found));
        }
        Ok(result)
    })
}

/// GitHub has no cross-repository run list, so the most recently pushed repositories are asked.
fn recent_runs(client: &Client, repos: &[String]) -> Result<Vec<Run>, Error> {
    let results: Vec<Result<Vec<Run>, Error>> = std::thread::scope(|scope| {
        let tasks: Vec<_> = repos
            .iter()
            .map(|repo| scope.spawn(move || client.runs(repo, 8)))
            .collect();
        tasks.into_iter().filter_map(|t| t.join().ok()).collect()
    });
    // Replacing the list after a limit would drop the runs of every repository that was refused.
    if let Some(limit) = results.iter().find_map(|r| match r {
        Err(Error::RateLimited(limit)) => Some(*limit),
        _ => None,
    }) {
        return Err(Error::RateLimited(limit));
    }
    if results.iter().all(Result::is_err) {
        if let Some(Err(first)) = results.into_iter().next() {
            return Err(first);
        }
        return Ok(Vec::new());
    }
    let mut runs: Vec<Run> = results.into_iter().flatten().flatten().collect();
    runs.sort_by_key(|r| std::cmp::Reverse(r.created_at));
    Ok(runs)
}

impl Main {
    /// Reads the remembered sign-in, if there is one.
    pub fn restore_connection(&mut self, cx: &mut Context<Self>) {
        let Some(saved) = persist::connection() else {
            self.starting = false;
            return;
        };
        self.remember = true;
        self.connect(saved, true, cx);
    }

    pub fn connect_token(&mut self, token: &str, cx: &mut Context<Self>) {
        // A long token copied from a terminal can arrive wrapped over several lines.
        let token: String = token.chars().filter(|c| !c.is_whitespace()).collect();
        if token.is_empty() {
            self.sign_in.message = Some("Paste a token first.".into());
            return;
        }
        let mut credential = Credential::token(token);
        match crate::github::server(&self.fields.server.read(cx).value()) {
            Ok(host) => credential.host = host,
            Err(e) => {
                self.sign_in.message = Some(e.to_string());
                return;
            }
        }
        self.connect(credential, false, cx);
    }

    /// Checks the credential with GitHub before using it.
    pub fn connect(&mut self, credential: Credential, restoring: bool, cx: &mut Context<Self>) {
        if self.sign_in.connecting {
            return;
        }
        self.sign_in.connecting = true;
        self.sign_in.message = None;
        self.sign_in.can_retry = false;
        let generation = self.generation;
        let client = Arc::new(Client::new(credential));
        // Renewed tokens are saved only while the sign-in is to be remembered.
        let keep = self.keep_renewed.clone();
        keep.store(self.remember, Ordering::SeqCst);
        client.on_renewed(move |renewed| {
            if keep.load(Ordering::SeqCst) {
                let _ = persist::save_connection(&renewed);
            }
        });
        let checking = client.clone();
        cx.spawn(async move |this, cx| {
            // A token that was just made can take a moment to be known everywhere.
            let mut tries = 1;
            let result = loop {
                let asked = checking.clone();
                let result = cx
                    .background_executor()
                    .spawn(async move { asked.viewer() })
                    .await;
                match result {
                    Err(Error::Api(_) | Error::Network(_)) if tries < 3 => {
                        cx.background_executor()
                            .timer(Duration::from_secs(tries * 2))
                            .await;
                        tries += 1;
                    }
                    other => break other,
                }
            };
            let _ = this.update(cx, |this, cx| {
                if this.generation != generation {
                    return;
                }
                this.sign_in.connecting = false;
                this.starting = false;
                match result {
                    Ok(viewer) => this.connected(client, viewer, restoring, cx),
                    Err(Error::Unauthorized) if restoring => {
                        persist::forget_connection();
                        persist::clear_workspace();
                        this.sign_in.message = Some(
                            "GitHub no longer accepts the saved connection. Sign in again.".into(),
                        );
                    }
                    Err(_) if restoring => {
                        this.sign_in.message = Some(
                            "Couldn’t restore the saved GitHub connection. Try again or sign in."
                                .into(),
                        );
                        this.sign_in.can_retry = true;
                    }
                    Err(Error::Unauthorized) => {
                        this.sign_in.message = Some("GitHub didn’t accept that token.".into())
                    }
                    Err(error) => {
                        this.sign_in.message = Some(format!(
                            "Signed in, but GitHub didn’t return your account: {error}"
                        ));
                        // Kept, so that trying again doesn't need another code.
                        this.sign_in.unchecked = Some(client.credential());
                        this.sign_in.can_retry = true;
                    }
                }
                cx.notify();
            });
        })
        .detach();
        cx.notify();
    }

    fn connected(
        &mut self,
        client: Arc<Client>,
        viewer: Viewer,
        restoring: bool,
        cx: &mut Context<Self>,
    ) {
        let remember = self.remember;
        self.reset();
        self.remember = remember;
        let credential = client.credential();
        crate::github::set_server(&credential.host);
        let owner = if credential.host.is_empty() {
            persist::owner(credential.cache_key())
        } else {
            persist::owner(&format!("{}:{}", credential.host, credential.cache_key()))
        };
        if remember {
            if persist::save_connection(&credential).is_err() {
                self.banner = Some("Couldn’t save the GitHub connection on this Mac.".into());
            }
        } else {
            persist::forget_connection();
            persist::clear_workspace();
        }
        if let Some(snapshot) = persist::snapshot(&owner) {
            client.restore_cli_repos(&viewer.login, &snapshot.repos);
            self.restore(snapshot);
        }
        let workspace = persist::workspace(&owner).filter(|_| restoring && remember);
        if let Some(workspace) = workspace {
            self.store.picked_branch = workspace.branches;
            self.location = workspace.location;
        }
        self.store.personal = persist::personal(&owner);
        self.owner = Some(owner);
        self.store.viewer = Some(viewer);
        self.client = Some(client);
        self.signed_in = true;
        self.load_location(cx);
        self.start_polling(cx);
    }

    fn restore(&mut self, snapshot: Snapshot) {
        self.store.viewer = snapshot.viewer;
        self.store.pulls = snapshot.pulls.into_iter().collect();
        self.store.issues = snapshot.issues;
        self.store.repos = snapshot.repos;
        self.store.projects = snapshot.projects;
        self.store.runs = snapshot.runs;
        self.store.inbox.loaded = !snapshot.inbox.is_empty();
        self.store.inbox.items = snapshot.inbox;
    }

    pub fn save_snapshot(&self) {
        let (Some(owner), false) = (&self.owner, self.demo) else {
            return;
        };
        let store = &self.store;
        persist::save_snapshot(&Snapshot {
            owner: owner.clone(),
            viewer: store.viewer.clone(),
            pulls: store.pulls.iter().map(|(f, p)| (*f, p.clone())).collect(),
            issues: store.issues.clone(),
            repos: store.repos.clone(),
            projects: store.projects.clone(),
            runs: store.runs.clone(),
            inbox: store.inbox.items.clone(),
        });
    }

    pub fn save_workspace(&self) {
        let (Some(owner), false, true) = (&self.owner, self.demo, self.remember) else {
            return;
        };
        persist::save_workspace(&Workspace {
            owner: owner.clone(),
            location: self.location.clone(),
            branches: self.store.picked_branch.clone(),
        });
    }

    pub fn set_remember(&mut self, remember: bool) {
        self.remember = remember;
        self.keep_renewed.store(remember, Ordering::SeqCst);
        // The demo leaves alone what is kept on this Mac.
        if self.demo {
            return;
        }
        if !remember {
            persist::forget_connection();
            persist::clear_workspace();
            self.sign_in.can_retry = false;
            self.sign_in.message = None;
            return;
        }
        if let (Some(client), true, false) = (&self.client, self.signed_in, self.demo) {
            if persist::save_connection(&client.credential()).is_err() {
                self.banner = Some("Couldn’t save the GitHub connection on this Mac.".into());
            }
            self.save_workspace();
        }
    }

    pub fn sign_out(&mut self, message: Option<String>) {
        if !self.demo {
            if let Some(owner) = &self.owner {
                self.store.personal.notes.clear();
                self.store.personal.snoozed.clear();
                let _ = persist::save_personal(owner, &self.store.personal);
            }
            persist::forget_drafts();
            persist::forget_connection();
            persist::clear_caches();
        }
        self.drafts.clear();
        self.remember = false;
        self.keep_renewed.store(false, Ordering::SeqCst);
        self.reset();
        self.sign_in.message = message;
    }

    /// Back to the sign-in page. Late answers to the old session are dropped.
    pub fn reset(&mut self) {
        self.generation += 1;
        self.client = None;
        self.owner = None;
        crate::github::set_server("");
        self.signed_in = false;
        self.diff = Default::default();
        self.pictures.clear();
        self.writing = false;
        self.demo = false;
        self.store = Default::default();
        self.store.inbox.unread_only = self.settings.unread_only;
        self.repo_lists.clear();
        self.collapsed.clear();
        self.location = Default::default();
        self.last_area.clear();
        self.landed = false;
        self.back.clear();
        self.forward.clear();
        self.banner = None;
        self.sheet = None;
        self.quick = None;
        self.refreshing = false;
        self.activity = Default::default();
        self.sign_in = SignIn::default();
    }

    // Browser sign-in

    pub fn browser_sign_in(&mut self, cx: &mut Context<Self>) {
        let cancelled = Arc::new(AtomicBool::new(false));
        self.sign_in.cancel = Some(cancelled.clone());
        self.sign_in.code = None;
        self.sign_in.message = None;
        let generation = self.generation;
        cx.spawn(async move |this, cx| {
            let code = cx
                .background_executor()
                .spawn(async { signin::request_code() })
                .await;
            let waiting = this
                .update(cx, |this, cx| {
                    if this.generation != generation || cancelled.load(Ordering::SeqCst) {
                        return None;
                    }
                    cx.notify();
                    match code {
                        Ok(code) => {
                            this.sign_in.code = Some(code.clone());
                            cx.write_to_clipboard(ClipboardItem::new_string(
                                code.user_code.clone(),
                            ));
                            cx.open_url(&code.url);
                            Some((code, cancelled.clone()))
                        }
                        Err(error) => {
                            this.sign_in.cancel = None;
                            this.sign_in.message = Some(error.to_string());
                            None
                        }
                    }
                })
                .ok()
                .flatten();
            let Some((code, cancelled)) = waiting else {
                return;
            };
            let flag = cancelled.clone();
            let token = cx
                .background_executor()
                .spawn(async move { signin::wait_for_token(&code, &flag) })
                .await;
            let _ = this.update(cx, |this, cx| {
                if this.generation != generation || cancelled.load(Ordering::SeqCst) {
                    return;
                }
                this.sign_in.cancel = None;
                this.sign_in.code = None;
                match token {
                    Ok(Some(credential)) => this.connect(credential, false, cx),
                    Ok(None) => {}
                    Err(error) => this.sign_in.message = Some(error.to_string()),
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn cancel_sign_in(&mut self) {
        if let Some(cancel) = self.sign_in.cancel.take() {
            cancel.store(true, Ordering::SeqCst);
        }
        self.sign_in.code = None;
    }

    // Refreshing

    fn start_polling(&mut self, cx: &mut Context<Self>) {
        let generation = self.generation;
        cx.spawn(async move |this, cx| {
            let mut tick = 0u64;
            let mut due = Utc::now();
            loop {
                let alive = this.update(cx, |this, cx| {
                    if this.generation != generation {
                        return false;
                    }
                    this.wake_notes(cx);
                    if Utc::now() >= due && !this.refreshing {
                        // Repositories and projects change slowly, so they are read less often.
                        this.refresh(tick.is_multiple_of(10), cx);
                        tick += 1;
                        due = Utc::now() + chrono::Duration::days(1);
                    }
                    if !this.refreshing {
                        if let Some(client) = &this.client {
                            let every = Duration::from_secs(this.settings.refresh_seconds);
                            let last = this.refreshed_at.unwrap_or_else(Utc::now);
                            due = client.rate_status().next_refresh(
                                last,
                                every,
                                &[Resource::Graphql],
                            );
                        }
                    }
                    true
                });
                if !matches!(alive, Ok(true)) {
                    break;
                }
                cx.background_executor().timer(Duration::from_secs(2)).await;
            }
        })
        .detach();
        self.watch_activity(cx);
    }

    /// Asks about once a minute whether there are new notifications, and reloads only then.
    fn watch_activity(&mut self, cx: &mut Context<Self>) {
        let (generation, Some(client)) = (self.generation, self.client.clone()) else {
            return;
        };
        cx.spawn(async move |this, cx| {
            let mut interval = 60;
            loop {
                cx.background_executor()
                    .timer(Duration::from_secs(interval))
                    .await;
                let Ok((current, since)) = this.update(cx, |this, _| {
                    (
                        this.generation == generation,
                        this.activity.last_modified.clone(),
                    )
                }) else {
                    break;
                };
                if !current {
                    break;
                }
                let asking = client.clone();
                let poll = cx
                    .background_executor()
                    .spawn(async move { asking.poll_activity(since.as_deref()) })
                    .await;
                let Ok(poll) = poll else { continue };
                interval = poll.interval.max(60);
                let _ = this.update(cx, |this, cx| {
                    if this.generation == generation && this.activity.observe(&poll) {
                        this.refresh(false, cx);
                    }
                });
            }
        })
        .detach();
    }

    /// Reads the lists and the inbox again; with `everything`, repositories and projects too.
    pub fn refresh(&mut self, everything: bool, cx: &mut Context<Self>) {
        let (Some(client), false, false) = (self.client.clone(), self.demo, self.refreshing) else {
            return;
        };
        self.refreshing = true;
        cx.notify();
        let generation = self.generation;
        let login = self
            .store
            .viewer
            .as_ref()
            .map(|v| v.login.clone())
            .unwrap_or_default();
        let pages: Vec<(PrFilter, usize)> = PrFilter::ALL
            .iter()
            .map(|f| (*f, self.pages_wanted(super::state::OpenList::Pulls(*f))))
            .collect();
        let issue_pages = self.pages_wanted(super::state::OpenList::Issues);
        cx.spawn(async move |this, cx| {
            let lists = {
                let client = client.clone();
                cx.background_executor()
                    .spawn(async move {
                        let viewer = client.viewer().ok();
                        run_queries(&client, &login, &pages)
                            .map(|pulls| Refreshed { viewer, pulls })
                    })
                    .await
            };
            let go_on = this
                .update(cx, |this, cx| {
                    if this.generation != generation {
                        return false;
                    }
                    cx.notify();
                    match lists {
                        Ok(found) => {
                            if let Some(viewer) = found.viewer {
                                this.store.viewer = Some(viewer);
                            }
                            this.store.pulls = found.pulls.into_iter().collect();
                            this.notify_about_new_prs();
                            this.banner = None;
                            this.load_inbox(cx);
                            // Quitting meanwhile shouldn't lose the lists.
                            this.save_snapshot();
                            true
                        }
                        Err(error) => {
                            this.finish_refresh(Some(error));
                            false
                        }
                    }
                })
                .unwrap_or(false);
            if !go_on {
                return;
            }
            if everything {
                let asking = client.clone();
                let (repos, projects) = cx
                    .background_executor()
                    .spawn(async move { (asking.repositories(), asking.projects()) })
                    .await;
                let _ = this.update(cx, |this, cx| {
                    if this.generation != generation {
                        return;
                    }
                    match repos {
                        Ok(repos) => this.store.repos = repos,
                        Err(error) => this.banner = Some(error.to_string()),
                    }
                    match projects {
                        Ok(projects) => {
                            this.store.projects = projects;
                            this.store.projects_error = None;
                        }
                        Err(error) => this.store.projects_error = Some(error.to_string()),
                    }
                    cx.notify();
                });
            }
            let Ok(Some(repos)) = this.update(cx, |this, _| {
                (this.generation == generation).then(|| this.store.repos.clone())
            }) else {
                return;
            };
            let targets: Vec<_> = repos
                .iter()
                .filter(|r| !r.archived)
                .take(20)
                .map(|r| r.full_name.clone())
                .collect();
            let asking = client.clone();
            let issues = cx
                .background_executor()
                .spawn(async move { asking.repository_issues(&repos, issue_pages) });
            let asking = client.clone();
            let runs = cx
                .background_executor()
                .spawn(async move { recent_runs(&asking, &targets) });
            let result = issues.await;
            let _ = this.update(cx, |this, cx| {
                if this.generation != generation {
                    return;
                }
                match result {
                    Ok((items, counts)) => {
                        this.store.issues_error =
                            (counts.len() < this.store.repos.len()).then(|| {
                                "Some repositories could not be read. Refresh to try again."
                                    .to_string()
                            });
                        this.store.issues = items;
                        for repo in &mut this.store.repos {
                            if let Some(count) = counts.get(&repo.full_name) {
                                repo.open_issues = *count;
                            }
                        }
                    }
                    Err(error) => this.store.issues_error = Some(error.to_string()),
                }
                cx.notify();
            });
            let runs = runs.await;
            let _ = this.update(cx, |this, cx| {
                if this.generation != generation {
                    return;
                }
                match runs {
                    Ok(runs) => {
                        this.store.runs = runs;
                        this.store.runs_error = None;
                    }
                    Err(error) => this.store.runs_error = Some(error.to_string()),
                }
                this.finish_refresh(None);
                cx.notify();
            });
        })
        .detach();
    }

    fn finish_refresh(&mut self, error: Option<Error>) {
        self.refreshing = false;
        self.refreshed_at = Some(Utc::now());
        match error {
            None => self.store.last_updated = Some(Utc::now()),
            Some(Error::Unauthorized) => {
                return self.sign_out(Some(
                    "Your GitHub connection expired. Sign in again.".into(),
                ))
            }
            // The rate banner says so, and goes away by itself.
            Some(Error::RateLimited(_)) => self.banner = None,
            Some(error) => self.banner = Some(error.to_string()),
        }
        self.save_snapshot();
    }

    fn notify_about_new_prs(&mut self) {
        let mut watched: Vec<(PrFilter, WorkItem)> = Vec::new();
        for filter in [PrFilter::ReviewRequested, PrFilter::MyRepos] {
            // Only the first page: what "Load more" brought in is old, not new.
            if let Some(pages) = self.store.pulls.get(&filter) {
                watched.extend(pages.items.iter().take(50).map(|p| (filter, p.clone())));
            }
        }
        if let Some(known) = &self.store.known_prs {
            let login = self
                .store
                .viewer
                .as_ref()
                .map(|v| v.login.clone())
                .unwrap_or_default();
            let mut fresh: Vec<(PrFilter, WorkItem)> = Vec::new();
            for (filter, pr) in &watched {
                if pr.author != login
                    && !known.contains(&pr.id)
                    && !fresh.iter().any(|f| f.1.id == pr.id)
                    && !self.recently_announced(&pr.reference())
                {
                    fresh.push((*filter, pr.clone()));
                }
            }
            if self.settings.notifications {
                for (filter, pr) in fresh.into_iter().take(3) {
                    let title = if filter == PrFilter::ReviewRequested {
                        "Review requested"
                    } else {
                        "New pull request"
                    };
                    self.announce(title, &pr.reference(), &pr.title, &pr.url);
                }
            }
        }
        let ids = watched.into_iter().map(|w| w.1.id);
        self.store
            .known_prs
            .get_or_insert_with(Default::default)
            .extend(ids);
    }

    fn recently_announced(&self, reference: &str) -> bool {
        self.store
            .announced
            .get(reference)
            .is_some_and(|at| Utc::now() - *at < chrono::Duration::minutes(15))
    }

    pub fn announce(&mut self, title: &str, reference: &str, body: &str, url: &str) {
        if self.recently_announced(reference) {
            return;
        }
        self.store.announced.insert(reference.into(), Utc::now());
        crate::mac::notify(title, reference, body, url);
    }
}
