//! What the app knows: lists, what was opened, and where the window is.

use crate::github::SearchResults;
use crate::model::*;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

/// Something read from GitHub: what is there, whether more is on the way, and what went wrong.
#[derive(Clone, Debug)]
pub struct Load<T> {
    pub value: Option<T>,
    pub loading: bool,
    pub error: Option<String>,
}

impl<T> Default for Load<T> {
    fn default() -> Self {
        Self {
            value: None,
            loading: false,
            error: None,
        }
    }
}

impl<T> Load<T> {
    pub fn ready(value: T) -> Self {
        Self {
            value: Some(value),
            loading: false,
            error: None,
        }
    }

    /// Keeps what was there if the new read failed.
    pub fn finish(&mut self, result: Result<T, String>) {
        self.loading = false;
        match result {
            Ok(value) => {
                self.value = Some(value);
                self.error = None;
            }
            Err(message) => self.error = Some(message),
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug, Serialize, Deserialize)]
pub enum RunFilter {
    All,
    Failed,
    Active,
}

impl RunFilter {
    pub const ALL: [Self; 3] = [Self::All, Self::Failed, Self::Active];

    pub fn title(self) -> &'static str {
        match self {
            Self::All => "All Runs",
            Self::Failed => "Failed",
            Self::Active => "In Progress",
        }
    }

    pub fn includes(self, run: &Run) -> bool {
        match self {
            Self::All => true,
            Self::Failed => run.state() == RunState::Failure,
            Self::Active => run.state().active(),
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Default, Debug, Serialize, Deserialize)]
pub enum RepoTab {
    #[default]
    Code,
    Commits,
    PullRequests,
    Issues,
    Actions,
    Releases,
    Discussions,
    Security,
    Branches,
    Settings,
}

impl RepoTab {
    pub const ALL: [Self; 10] = [
        Self::Code,
        Self::Commits,
        Self::PullRequests,
        Self::Issues,
        Self::Actions,
        Self::Releases,
        Self::Discussions,
        Self::Security,
        Self::Branches,
        Self::Settings,
    ];

    pub fn title(self) -> &'static str {
        match self {
            Self::Code => "Code",
            Self::Commits => "Commits",
            Self::PullRequests => "Pull Requests",
            Self::Issues => "Issues",
            Self::Actions => "Actions",
            Self::Releases => "Releases",
            Self::Discussions => "Discussions",
            Self::Security => "Security",
            Self::Branches => "Branches",
            Self::Settings => "Settings",
        }
    }
}

#[derive(Clone, Default, PartialEq, Eq, Debug, Serialize, Deserialize)]
pub enum Selection {
    #[default]
    Overview,
    Inbox,
    Pulls(PrFilter),
    Issues,
    Runs(RunFilter),
    Repositories,
    Repo(String),
    Projects,
    Project(String),
}

/// The sections of the top bar.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Area {
    Repos,
    Pulls,
    Issues,
    Actions,
    Projects,
    Inbox,
}

impl Selection {
    pub fn area(&self) -> Area {
        match self {
            Self::Overview | Self::Repositories | Self::Repo(_) => Area::Repos,
            Self::Pulls(_) => Area::Pulls,
            Self::Issues => Area::Issues,
            Self::Runs(_) => Area::Actions,
            Self::Inbox => Area::Inbox,
            Self::Projects | Self::Project(_) => Area::Projects,
        }
    }

    pub fn title(&self) -> String {
        match self {
            Self::Overview => "Overview".into(),
            Self::Inbox => "Notifications".into(),
            Self::Pulls(filter) => filter.title().into(),
            Self::Issues => "Issues".into(),
            Self::Runs(filter) => filter.title().into(),
            Self::Repositories => "Repositories".into(),
            Self::Repo(name) => name.clone(),
            Self::Projects => "Projects".into(),
            Self::Project(_) => "Project".into(),
        }
    }
}

/// What a detail pane shows.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub enum Route {
    Item(Box<WorkItem>),
    Repo(String),
    Run(Box<Run>),
    Code(Box<CodeLocation>),
    Notification(Box<Notification>),
    /// A repository and a commit of it.
    Commit(String, String),
    /// A repository and a discussion's id.
    Discussion(String, String),
}

impl Route {
    pub fn key(&self) -> String {
        match self {
            Self::Item(i) => format!("item:{}", i.id),
            Self::Repo(r) => format!("repo:{r}"),
            Self::Run(r) => format!("run:{}", r.id),
            Self::Code(c) => format!("code:{}", c.key()),
            Self::Notification(n) => format!("note:{}", n.id),
            Self::Commit(repo, sha) => format!("commit:{repo}:{sha}"),
            Self::Discussion(_, id) => format!("discussion:{id}"),
        }
    }
}

#[derive(Clone, Default, Debug, Serialize, Deserialize)]
pub struct Location {
    pub selection: Selection,
    pub selected: Option<Route>,
    pub path: Vec<Route>,
    pub repo_tab: RepoTab,
    pub pr_state: PrState,
    pub pr_repo: Option<String>,
}

impl Location {
    pub fn page(selection: Selection) -> Self {
        Self {
            selection,
            ..Self::default()
        }
    }

    pub fn same(&self, other: &Self) -> bool {
        let keys = |l: &Self| {
            let selected = l.selected.as_ref().map(Route::key);
            let path: Vec<String> = l.path.iter().map(Route::key).collect();
            (selected, path)
        };
        self.selection == other.selection
            && self.repo_tab == other.repo_tab
            && keys(self) == keys(other)
    }

    /// What the detail pane or the whole page shows.
    pub fn top(&self) -> Option<&Route> {
        self.path.last().or(self.selected.as_ref())
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum OpenList {
    Pulls(PrFilter),
    Issues,
}

/// What a list beyond the open ones is of.
#[derive(Clone, PartialEq, Eq, Hash, Debug)]
pub enum Scope {
    Filter(PrFilter),
    Repo(String),
    RepoIssues(String),
}

#[derive(Clone, Default, PartialEq, Eq, Hash, Debug)]
pub struct ItemFilters {
    pub author: String,
    pub assignee: String,
    pub label: String,
}

impl ItemFilters {
    pub fn is_empty(&self) -> bool {
        self.qualifiers().is_empty()
    }

    /// The search qualifiers, leaving out anything that isn't a login.
    pub fn qualifiers(&self) -> String {
        let login = |text: &str| {
            let text = text.trim();
            let name = text.trim_start_matches('@');
            let valid =
                !name.is_empty() && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-');
            (text == "@me")
                .then(|| text.to_string())
                .or_else(|| valid.then(|| name.to_string()))
        };
        let mut result = String::new();
        if let Some(author) = login(&self.author) {
            result += &format!(" author:{author}");
        }
        if let Some(assignee) = login(&self.assignee) {
            result += &format!(" assignee:{assignee}");
        }
        let label = self.label.trim();
        if !label.is_empty() {
            result += &format!(
                " label:\"{}\"",
                label.replace('\\', "\\\\").replace('"', "\\\"")
            );
        }
        result
    }
}

#[derive(Clone, PartialEq, Eq, Hash, Debug)]
pub struct HistoryKey {
    pub scope: Scope,
    pub state: PrState,
    pub filters: ItemFilters,
}

impl HistoryKey {
    pub fn queries(&self, login: &str) -> Vec<String> {
        let base = match &self.scope {
            Scope::Filter(filter) => filter.queries(login, self.state),
            Scope::Repo(name) => {
                let state = if self.state == PrState::Open {
                    "is:open"
                } else {
                    self.state.qualifier()
                };
                vec![format!("repo:{name} is:pr {state} sort:updated-desc")]
            }
            Scope::RepoIssues(name) => {
                let state = if self.state == PrState::Closed {
                    "closed"
                } else {
                    "open"
                };
                vec![format!("repo:{name} is:issue is:{state} sort:updated-desc")]
            }
        };
        base.into_iter()
            .map(|q| q + &self.filters.qualifiers())
            .collect()
    }
}

/// The state and filters picked on a repository's Pull Requests or Issues tab.
#[derive(Clone, Default, Debug)]
pub struct ListChoice {
    pub state: PrState,
    pub filters: ItemFilters,
}

#[derive(Default)]
pub struct Inbox {
    pub items: Vec<Notification>,
    pub has_older: bool,
    pub has_more_unread: bool,
    pub pages: usize,
    pub loaded: bool,
    pub loading: bool,
    pub error: Option<String>,
    pub unread_only: bool,
    pub reason: usize,
    pub fetched_at: Option<Date>,
}

#[derive(Default)]
pub struct RepoData {
    /// Repositories opened outside the viewer's directory.
    pub counts: Load<(i64, i64)>,
    pub items: Load<(ItemPages, ItemPages)>,
    pub items_revision: u64,
    pub pr_pages: usize,
    pub issue_pages: usize,
    pub releases: Load<Vec<Release>>,
    pub builds: Load<Vec<Run>>,
    pub branches: Load<Vec<Branch>>,
    pub workflows: Load<Vec<Workflow>>,
    pub runs: Load<Vec<Run>>,
}

#[derive(Default)]
pub struct RunData {
    pub run: Option<Run>,
    pub jobs: Load<Vec<Job>>,
    pub artifacts: Load<Vec<Artifact>>,
    pub open_job: Option<i64>,
    pub logs: HashMap<i64, Load<JobLog>>,
}

pub enum Picture {
    Loading,
    Ready(Arc<gpui_kit::Image>),
    Missing,
}

/// Everything read for the signed in account. Signing out replaces it.
#[derive(Default)]
pub struct Store {
    pub personal: crate::persist::Personal,
    pub viewer: Option<Viewer>,
    pub pulls: HashMap<PrFilter, ItemPages>,
    pub issues: ItemPages,
    pub issue_filter: u8,
    pub issues_error: Option<String>,
    pub list_pages: HashMap<OpenList, usize>,
    pub history: HashMap<HistoryKey, Load<ItemPages>>,
    pub history_pages: HashMap<HistoryKey, usize>,
    pub repos: Vec<Repo>,
    pub projects: Vec<Project>,
    pub projects_error: Option<String>,
    pub runs: Vec<Run>,
    pub runs_error: Option<String>,
    pub inbox: Inbox,
    pub details: HashMap<String, Load<ItemDetail>>,
    /// Commit lists by `Main::commits_key`, and the pages asked for of each branch's.
    pub commits: HashMap<String, Load<Vec<Commit>>>,
    pub commit_pages: HashMap<String, usize>,
    pub commit: HashMap<String, Load<CommitDetail>>,
    pub issue_forms: HashMap<String, Load<IssueForm>>,
    /// The newer pages' reads, and which of them a change has made out of date.
    pub data: HashMap<String, Load<serde_json::Value>>,
    pub stale: HashSet<String>,
    pub depth: HashMap<String, Depth>,
    pub repo: HashMap<String, RepoData>,
    pub listings: HashMap<String, Load<Listing>>,
    pub files: HashMap<String, Load<CodeFile>>,
    /// The branch last picked on each repository's Code tab.
    pub picked_branch: HashMap<String, String>,
    pub run_data: HashMap<i64, RunData>,
    pub boards: HashMap<String, Load<ProjectBoard>>,
    pub project_info: HashMap<String, Load<ProjectInfo>>,
    /// Pull request ids already seen, so that only new ones are announced.
    pub known_prs: Option<HashSet<String>>,
    pub announced: HashMap<String, Date>,
    pub searches: HashMap<String, (std::time::Instant, SearchResults)>,
    pub last_updated: Option<Date>,
}

impl Store {
    pub fn can_push(&self, name: &str) -> bool {
        self.repo_named(name).is_none_or(Repo::can_push)
    }

    pub fn repo_named(&self, name: &str) -> Option<&Repo> {
        self.repos.iter().find(|r| r.full_name == name)
    }

    /// None means the repository hasn't been read yet. A known zero is useful too.
    pub fn open_counts(&self, name: &str) -> Option<(i64, i64)> {
        self.repo_named(name)
            .map(|r| (r.open_prs, r.open_issues))
            .or_else(|| {
                let data = self.repo.get(name)?;
                data.items
                    .value
                    .as_ref()
                    .map(|(prs, issues)| (prs.total, issues.total))
                    .or(data.counts.value)
            })
    }

    pub fn finish_repo_items(
        &mut self,
        name: &str,
        revision: u64,
        result: Result<(ItemPages, ItemPages), String>,
    ) {
        let Some(data) = self.repo.get_mut(name) else {
            return;
        };
        if data.items_revision != revision {
            return;
        }
        if let Ok((prs, issues)) = &result {
            if let Some(repo) = self.repos.iter_mut().find(|r| r.full_name == name) {
                repo.open_prs = prs.total;
                repo.open_issues = issues.total;
            }
        }
        data.items.finish(result);
    }

    /// The repository, or a bare stand-in while the list isn't read.
    pub fn repo_or_stub(&self, name: &str) -> Repo {
        self.repo_named(name).cloned().unwrap_or_else(|| Repo {
            full_name: name.into(),
            url: format!("https://{}/{name}", crate::github::web_host()),
            ..Repo::default()
        })
    }

    pub fn open_list(&self, list: OpenList) -> ItemPages {
        match list {
            OpenList::Pulls(filter) => self.pulls.get(&filter).cloned().unwrap_or_default(),
            OpenList::Issues => self.issues.clone(),
        }
    }

    pub fn unread(&self) -> usize {
        self.inbox
            .items
            .iter()
            .filter(|n| n.unread && !self.personal.snoozed.contains_key(&n.id))
            .count()
    }

    /// Every pull request and issue in memory, once each, newest first.
    pub fn loaded_items(&self) -> Vec<WorkItem> {
        let mut seen = HashSet::new();
        let mut all: Vec<&WorkItem> = self
            .pulls
            .values()
            .flat_map(|p| &p.items)
            .chain(&self.issues.items)
            .chain(
                self.repo
                    .values()
                    .filter_map(|r| r.items.value.as_ref())
                    .flat_map(|v| v.0.items.iter().chain(&v.1.items)),
            )
            .chain(
                self.history
                    .values()
                    .filter_map(|h| h.value.as_ref())
                    .flat_map(|p| &p.items),
            )
            .chain(
                self.boards
                    .values()
                    .filter_map(|b| b.value.as_ref())
                    .flat_map(|b| b.cards.iter().map(|c| &c.item)),
            )
            .collect();
        all.sort_by_key(|i| std::cmp::Reverse(i.updated_at));
        all.into_iter()
            .filter(|i| i.number > 0 && seen.insert(i.id.clone()))
            .cloned()
            .collect()
    }
}

#[cfg(test)]
mod repo_count_tests {
    use super::*;

    fn pages(total: i64) -> ItemPages {
        ItemPages {
            total,
            has_more: total > 50,
            ..Default::default()
        }
    }

    #[test]
    fn unknown_counts_are_distinct_from_empty_lists() {
        let mut store = Store::default();
        assert_eq!(store.open_counts("org/app"), None);
        store.repo.entry("org/app".into()).or_default().counts = Load::ready((5, 10));
        assert_eq!(store.open_counts("org/app"), Some((5, 10)));
        store.finish_repo_items("org/app", 0, Ok((pages(0), pages(123))));
        assert_eq!(store.open_counts("org/app"), Some((0, 123)));
    }

    #[test]
    fn latest_open_totals_update_the_directory_and_survive_errors() {
        let mut store = Store::default();
        store.repos.push(Repo {
            full_name: "org/app".into(),
            open_prs: 9,
            open_issues: 42,
            ..Default::default()
        });
        assert_eq!(store.open_counts("org/app"), Some((9, 42)));
        store
            .repo
            .entry("org/app".into())
            .or_default()
            .items_revision = 2;
        store.finish_repo_items("org/app", 2, Ok((pages(71), pages(0))));
        store.finish_repo_items("org/app", 1, Ok((pages(3), pages(12))));
        store.finish_repo_items("org/app", 2, Err("offline".into()));
        assert_eq!(store.open_counts("org/app"), Some((71, 0)));
        assert_eq!(store.repos[0].open_issues, 0);
        assert_eq!(
            store.repo["org/app"].items.value.as_ref().unwrap().0.total,
            71
        );
    }
}
