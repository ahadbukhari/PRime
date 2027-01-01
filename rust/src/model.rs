//! GitHub data models.

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

pub type Date = DateTime<Utc>;

fn epoch() -> Date {
    DateTime::<Utc>::UNIX_EPOCH
}

#[derive(Clone, Default, Debug, Serialize, Deserialize, PartialEq)]
pub struct Viewer {
    pub login: String,
    pub name: Option<String>,
}

// Work items

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum ItemKind {
    #[default]
    PullRequest,
    Issue,
    Draft,
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum ItemState {
    #[default]
    Open,
    Closed,
    Merged,
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum CiStatus {
    Success,
    Failure,
    Pending,
    #[default]
    None,
}

impl CiStatus {
    pub fn rollup(state: Option<&str>) -> Self {
        match state {
            Some("SUCCESS") => Self::Success,
            Some("FAILURE" | "ERROR") => Self::Failure,
            Some("PENDING" | "EXPECTED") => Self::Pending,
            _ => Self::None,
        }
    }
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum ReviewStatus {
    Approved,
    ChangesRequested,
    ReviewRequired,
    #[default]
    None,
}

#[derive(Clone, Default, Debug, PartialEq, Serialize, Deserialize)]
pub struct Label {
    pub name: String,
    pub color: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum MergeMethod {
    #[default]
    Merge,
    Squash,
    Rebase,
}

impl MergeMethod {
    pub const ALL: [Self; 3] = [Self::Merge, Self::Squash, Self::Rebase];

    pub fn raw(self) -> &'static str {
        match self {
            Self::Merge => "merge",
            Self::Squash => "squash",
            Self::Rebase => "rebase",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Merge => "Create a merge commit",
            Self::Squash => "Squash and merge",
            Self::Rebase => "Rebase and merge",
        }
    }

    pub fn button_title(self) -> &'static str {
        match self {
            Self::Merge => "Merge pull request",
            _ => self.label(),
        }
    }

    pub fn explanation(self, commits: Option<i64>) -> String {
        let subject = match commits {
            Some(1) => "The 1 commit".to_string(),
            Some(n) => format!("The {n} commits"),
            None => "The commits".into(),
        };
        match self {
            Self::Merge => {
                "All commits from this branch will be added to the base branch via a merge commit."
                    .into()
            }
            Self::Squash => format!(
                "{subject} from this branch will be combined into one commit in the base branch."
            ),
            Self::Rebase => {
                format!("{subject} from this branch will be rebased and added to the base branch.")
            }
        }
    }
}

#[derive(Clone, Default, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct WorkItem {
    pub id: String,
    pub kind: ItemKind,
    pub number: i64,
    pub title: String,
    pub body: String,
    pub url: String,
    /// "owner/name". Empty for project draft issues.
    pub repo: String,
    pub author: String,
    pub assignees: Vec<String>,
    pub state: ItemState,
    pub updated_at: Option<Date>,
    pub comment_count: i64,
    pub labels: Vec<Label>,
    pub is_draft: bool,
    pub mergeable: String,
    pub additions: i64,
    pub deletions: i64,
    pub head_sha: Option<String>,
    pub commit_count: Option<i64>,
    pub merge_methods: Vec<MergeMethod>,
    pub head_branch: Option<String>,
    pub base_branch: Option<String>,
    pub ci: CiStatus,
    pub review: ReviewStatus,
}

impl WorkItem {
    pub fn reference(&self) -> String {
        if self.number == 0 {
            self.repo.clone()
        } else {
            format!("{} #{}", self.repo, self.number)
        }
    }

    pub fn matches(&self, search: &str) -> bool {
        search.is_empty()
            || self.assignees.iter().any(|login| {
                login
                    .to_lowercase()
                    .contains(&search.trim_start_matches('@').to_lowercase())
            })
            || [&self.title, &self.reference(), &self.author]
                .iter()
                .any(|s| s.to_lowercase().contains(&search.to_lowercase()))
    }
}

#[derive(Clone, Default, Debug, Serialize, Deserialize)]
pub struct ChangedFile {
    pub filename: String,
    pub status: String,
    pub additions: i64,
    pub deletions: i64,
    pub patch: Option<String>,
    pub previous_filename: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PrFilter {
    ReviewRequested,
    Created,
    Assigned,
    MyRepos,
    Involved,
}

impl PrFilter {
    pub const ALL: [Self; 5] = [
        Self::ReviewRequested,
        Self::Created,
        Self::Assigned,
        Self::MyRepos,
        Self::Involved,
    ];

    pub fn title(self) -> &'static str {
        match self {
            Self::ReviewRequested => "Review Requests",
            Self::Created => "Created by Me",
            Self::Assigned => "Assigned to Me",
            Self::MyRepos => "In My Repos",
            Self::Involved => "Involving Me",
        }
    }

    /// One search per query; their results are combined.
    pub fn queries(self, login: &str, state: PrState) -> Vec<String> {
        let base = format!("is:pr {} sort:updated-desc ", state.qualifier());
        let people: Vec<String> = match self {
            // GitHub drops the request once you review, so past pull requests need both searches.
            Self::ReviewRequested if state != PrState::Open => {
                vec![
                    "review-requested:@me".into(),
                    "reviewed-by:@me -author:@me".into(),
                ]
            }
            Self::ReviewRequested => vec!["review-requested:@me".into()],
            Self::Created => vec!["author:@me".into()],
            Self::Assigned => vec!["assignee:@me".into()],
            Self::MyRepos => vec![format!("user:{login}")],
            Self::Involved => vec!["involves:@me".into()],
        };
        people.into_iter().map(|p| format!("{base}{p}")).collect()
    }
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PrState {
    #[default]
    Open,
    Merged,
    Closed,
    All,
}

impl PrState {
    pub const ALL: [Self; 4] = [Self::Open, Self::Merged, Self::Closed, Self::All];

    pub fn title(self) -> &'static str {
        match self {
            Self::Open => "Open",
            Self::Merged => "Merged",
            Self::Closed => "Closed",
            Self::All => "All",
        }
    }

    pub fn qualifier(self) -> &'static str {
        match self {
            Self::Open => "is:open archived:false",
            Self::Merged => "is:merged",
            Self::Closed => "is:closed is:unmerged",
            Self::All => "",
        }
    }
}

/// The pages of a list loaded so far, and whether GitHub has more.
#[derive(Clone, Default, Debug, Serialize, Deserialize)]
#[serde(default)]
pub struct ItemPages {
    pub items: Vec<WorkItem>,
    pub total: i64,
    pub has_more: bool,
}

impl ItemPages {
    /// Adds a page, leaving out anything that moved between pages while they were read.
    pub fn append(&mut self, page: Vec<WorkItem>) {
        let new: Vec<_> = page
            .into_iter()
            .filter(|p| !self.items.iter().any(|i| i.id == p.id))
            .collect();
        self.items.extend(new);
    }

    pub fn count(&self) -> i64 {
        if self.has_more {
            self.total.max(self.items.len() as i64)
        } else {
            self.items.len() as i64
        }
    }
}

// Repositories and projects

#[derive(Clone, Default, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Repo {
    pub via_cli: bool,
    pub viewer_permission: Option<String>,
    pub viewer_can_create_issues: Option<bool>,
    pub id: String,
    pub full_name: String,
    pub description: String,
    pub url: String,
    pub private: bool,
    pub fork: bool,
    pub archived: bool,
    pub stars: i64,
    pub forks: i64,
    pub open_prs: i64,
    pub open_issues: i64,
    pub language: Option<String>,
    pub language_color: Option<String>,
    pub default_branch: Option<String>,
    pub pushed_at: Option<Date>,
}

impl Repo {
    pub fn can_push(&self) -> bool {
        !self.archived
            && match self.viewer_permission.as_deref() {
                Some("WRITE" | "MAINTAIN" | "ADMIN") => true,
                Some(_) => false,
                None => !self.via_cli,
            }
    }

    pub fn can_open_issue(&self) -> bool {
        !self.archived && self.viewer_can_create_issues.unwrap_or(!self.via_cli)
    }

    pub fn role(&self) -> &'static str {
        match self.viewer_permission.as_deref() {
            Some("ADMIN") => "Admin",
            Some("MAINTAIN") => "Maintain",
            Some("WRITE") => "Write",
            Some("TRIAGE") => "Triage",
            Some("READ") => "Read",
            _ => "Checking access…",
        }
    }

    pub fn name(&self) -> &str {
        self.full_name.split_once('/').map_or("", |p| p.1)
    }
}

#[derive(Clone, Default, Debug, Serialize, Deserialize)]
pub struct Project {
    pub id: String,
    pub number: i64,
    pub title: String,
    pub summary: String,
    pub owner: String,
    pub url: String,
    pub closed: bool,
    pub item_count: i64,
    pub updated_at: Option<Date>,
}

#[derive(Clone, Default, Debug)]
pub struct StatusOption {
    pub id: String,
    pub name: String,
    pub color: String,
}

#[derive(Clone, Default, Debug)]
pub struct ProjectCard {
    /// The project item id (not the issue or pull request id).
    pub id: String,
    pub status: Option<String>,
    pub item: WorkItem,
}

#[derive(Clone, Default, Debug)]
pub struct ProjectBoard {
    pub project_id: String,
    pub status_field: Option<String>,
    pub columns: Vec<StatusOption>,
    pub cards: Vec<ProjectCard>,
}

#[derive(Clone, Default, Debug)]
pub struct ProjectInfo {
    pub readme: String,
    pub public: Option<bool>,
    pub created_at: Option<Date>,
    pub creator: Option<String>,
    pub repositories: Vec<String>,
}

// Conversation

#[derive(Clone, Debug)]
pub struct Reaction {
    pub content: String,
    pub count: i64,
    pub mine: bool,
}

pub const REACTIONS: [(&str, &str); 8] = [
    ("THUMBS_UP", "👍"),
    ("THUMBS_DOWN", "👎"),
    ("LAUGH", "😄"),
    ("HOORAY", "🎉"),
    ("CONFUSED", "😕"),
    ("HEART", "❤️"),
    ("ROCKET", "🚀"),
    ("EYES", "👀"),
];

pub fn emoji(content: &str) -> &'static str {
    REACTIONS
        .iter()
        .find(|r| r.0 == content)
        .map_or("•", |r| r.1)
}

#[derive(Clone, Default, Debug)]
pub struct Comment {
    pub id: String,
    pub author: String,
    pub body: String,
    pub created_at: Option<Date>,
    pub review_state: Option<String>,
    pub association: Option<String>,
    pub url: String,
    pub reactions: Vec<Reaction>,
    pub threads: Vec<ReviewThread>,
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Side {
    Left,
    #[default]
    Right,
}

impl Side {
    pub fn raw(self) -> &'static str {
        match self {
            Self::Left => "LEFT",
            Self::Right => "RIGHT",
        }
    }
}

#[derive(Clone, Default, Debug)]
pub struct ReviewThread {
    pub id: String,
    pub path: String,
    pub line: Option<i64>,
    pub side: Side,
    pub can_reply: bool,
    pub can_resolve: bool,
    pub can_unresolve: bool,
    pub resolved: bool,
    pub outdated: bool,
    pub diff_hunk: String,
    pub comments: Vec<Comment>,
}

// Read from GitHub in full; not every field is shown.
#[allow(dead_code)]
#[derive(Clone, Default, Debug)]
pub struct CommitEntry {
    pub id: String,
    pub sha: String,
    pub headline: String,
    pub author: String,
    pub date: Option<Date>,
    pub url: String,
    pub status: CiStatus,
}

// Read from GitHub in full; not every field is shown.
#[allow(dead_code)]
#[derive(Clone, Debug)]
pub struct Event {
    pub id: String,
    pub kind: String,
    pub label: Option<Label>,
    /// What happened, as the rest of a sentence that starts with the actor.
    pub text: String,
    pub actor: String,
    pub date: Option<Date>,
    pub url: String,
}

#[derive(Clone, Debug)]
pub enum Entry {
    Comment(Comment),
    Thread(ReviewThread),
    Commit(CommitEntry),
    Event(Event),
}

impl Entry {
    pub fn date(&self) -> Date {
        match self {
            Self::Comment(c) => c.created_at,
            Self::Thread(t) => t.comments.first().and_then(|c| c.created_at),
            Self::Commit(c) => c.date,
            Self::Event(e) => e.date,
        }
        .unwrap_or_else(epoch)
    }
}

#[derive(Clone, Debug)]
pub struct Reviewer {
    pub login: String,
    pub state: String,
    pub request_id: String,
}

#[derive(Clone, Debug)]
pub struct Check {
    pub name: String,
    pub status: CiStatus,
    pub outcome: String,
    pub url: String,
}

/// How much of a long pull request to read.
#[derive(Clone, Copy, Debug)]
pub struct Depth {
    pub file_pages: usize,
    pub timeline_pages: usize,
    pub thread_pages: usize,
}

pub const MAX_FILE_PAGES: usize = 30;

impl Default for Depth {
    fn default() -> Self {
        Self {
            file_pages: 3,
            timeline_pages: 1,
            thread_pages: 1,
        }
    }
}

#[derive(Clone, Default, Debug)]
pub struct Management {
    pub can_edit_title: bool,
    pub can_request_reviews: bool,
    pub can_assign: bool,
    pub can_label: bool,
    pub can_mark_ready: bool,
    pub can_convert_to_draft: bool,
    pub can_update_branch: bool,
    pub can_enable_auto_merge: bool,
    pub can_disable_auto_merge: bool,
    pub auto_merge: Option<(MergeMethod, Option<String>)>,
}

#[derive(Clone, Default, Debug)]
pub struct ItemDetail {
    pub item: WorkItem,
    pub opening: Comment,
    pub timeline: Vec<Entry>,
    pub files: Vec<ChangedFile>,
    /// Path to "VIEWED", "UNVIEWED" or "DISMISSED"; none while it can't be read.
    pub viewed: Option<std::collections::HashMap<String, String>>,
    pub reviewers: Vec<Reviewer>,
    pub assignees: Vec<String>,
    pub participants: Vec<String>,
    pub checks: Vec<Check>,
    pub milestone: Option<String>,
    pub extras: Extras,
    pub management: Management,
    pub truncated: bool,
    pub total_files: i64,
    pub can_load_more_files: bool,
    pub unloaded_threads: i64,
    pub unloaded_checks: i64,
}

impl ItemDetail {
    pub fn threads(&self) -> Vec<&ReviewThread> {
        self.timeline
            .iter()
            .flat_map(|e| match e {
                Entry::Comment(c) => c.threads.iter().collect(),
                Entry::Thread(t) => vec![t],
                _ => Vec::new(),
            })
            .collect()
    }
}

#[derive(Clone, Debug)]
pub struct Choice {
    pub id: String,
    pub title: String,
    pub color: Option<String>,
}

pub const TEAM_PREFIX: &str = "team/";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ManagedList {
    Reviewers,
    Assignees,
    Labels,
}

// Reviewing lines

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct LineRange {
    pub path: String,
    pub side: Side,
    pub line: i64,
    pub start_side: Option<Side>,
    pub start_line: Option<i64>,
}

impl LineRange {
    pub fn label(&self) -> String {
        let name = |side: Side, line: i64| {
            if side == Side::Left {
                format!("{line} (removed)")
            } else {
                line.to_string()
            }
        };
        let end = name(self.side, self.line);
        match self.start_line {
            Some(start) => format!(
                "Lines {} to {end}",
                name(self.start_side.unwrap_or(self.side), start)
            ),
            None => format!("Line {end}"),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct DraftComment {
    pub range: LineRange,
    pub body: String,
}

#[derive(Clone, Default, Debug, Serialize, Deserialize)]
pub struct ReviewDraft {
    pub commit: Option<String>,
    pub comments: Vec<DraftComment>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Verdict {
    Comment,
    Approve,
    RequestChanges,
}

impl Verdict {
    pub const ALL: [Self; 3] = [Self::Comment, Self::Approve, Self::RequestChanges];

    pub fn raw(self) -> &'static str {
        match self {
            Self::Comment => "COMMENT",
            Self::Approve => "APPROVE",
            Self::RequestChanges => "REQUEST_CHANGES",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Comment => "Comment",
            Self::Approve => "Approve",
            Self::RequestChanges => "Request changes",
        }
    }

    pub fn success(self) -> &'static str {
        match self {
            Self::Comment => "Review submitted.",
            Self::Approve => "Pull request approved.",
            Self::RequestChanges => "Changes requested.",
        }
    }
}

// New pull requests

#[derive(Clone, Debug)]
pub struct Branch {
    pub name: String,
    pub updated: Option<Date>,
}

#[derive(Clone, Default, Debug)]
pub struct Comparison {
    pub ahead: i64,
    pub behind: i64,
    pub files: usize,
    pub commits: Vec<String>,
    pub sole_message: Option<String>,
}

impl Comparison {
    pub fn suggestion(&self, head: &str) -> (String, String) {
        if let (1, Some(message)) = (self.ahead, &self.sole_message) {
            let (title, body) = message.split_once('\n').unwrap_or((message, ""));
            return (title.into(), body.trim().into());
        }
        let words = head
            .rsplit('/')
            .next()
            .unwrap_or(head)
            .replace(['-', '_'], " ");
        let mut chars = words.chars();
        let title = chars
            .next()
            .map(|c| c.to_uppercase().chain(chars).collect())
            .unwrap_or_default();
        let body = self
            .commits
            .iter()
            .map(|c| format!("- {c}"))
            .collect::<Vec<_>>()
            .join("\n");
        (title, body)
    }
}

// Code

#[derive(Clone, Default, Debug, PartialEq, Serialize, Deserialize)]
pub struct CodeLocation {
    pub repo: Repo,
    pub branch: String,
    pub path: String,
    pub directory: bool,
}

impl CodeLocation {
    pub fn root(repo: Repo) -> Self {
        let branch = repo.default_branch.clone().unwrap_or_else(|| "HEAD".into());
        Self {
            repo,
            branch,
            path: String::new(),
            directory: true,
        }
    }

    pub fn key(&self) -> String {
        format!(
            "{}\n{}\n{}\n{}",
            self.repo.full_name, self.branch, self.path, self.directory
        )
    }

    pub fn parent(&self) -> Self {
        let path = self.path.rsplit_once('/').map_or("", |p| p.0).to_string();
        Self {
            path,
            directory: true,
            ..self.clone()
        }
    }

    pub fn child(&self, path: &str, directory: bool) -> Self {
        Self {
            path: path.into(),
            directory,
            ..self.clone()
        }
    }

    pub fn qualified(&self) -> String {
        if self.branch == "HEAD" {
            self.branch.clone()
        } else {
            format!("refs/heads/{}", self.branch)
        }
    }

    pub fn web_url(&self) -> String {
        if self.path.is_empty() && Some(&self.branch) == self.repo.default_branch.as_ref() {
            return self.repo.url.clone();
        }
        let kind = if self.directory { "tree" } else { "blob" };
        let tail = if self.path.is_empty() {
            String::new()
        } else {
            format!("/{}", escape(&self.path, "/"))
        };
        format!(
            "{}/{kind}/{}{tail}",
            self.repo.url,
            escape(&self.branch, "/")
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum EntryKind {
    Folder,
    File,
    Symlink,
    Submodule,
}

#[derive(Clone, Debug)]
pub struct CodeEntry {
    pub name: String,
    pub path: String,
    pub kind: EntryKind,
}

#[derive(Clone, Debug)]
pub struct CommitSummary {
    pub oid: String,
    pub headline: String,
    pub author: String,
    pub date: Option<Date>,
}

#[derive(Clone, Default, Debug)]
pub struct Listing {
    pub entries: Vec<CodeEntry>,
    pub head: String,
    pub latest: Option<CommitSummary>,
    pub commit_count: i64,
    pub commits: std::collections::HashMap<String, CommitSummary>,
    pub readme: Option<String>,
}

pub fn is_markdown(name: &str) -> bool {
    let name = name.to_lowercase();
    name.ends_with(".md") || name.ends_with(".markdown")
}

pub fn is_image(path: &str) -> bool {
    let ext = path.rsplit('.').next().unwrap_or_default().to_lowercase();
    [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "ico", "svg",
    ]
    .contains(&ext.as_str())
}

impl Listing {
    pub fn readme_entry(&self) -> Option<&CodeEntry> {
        let found = |e: &&CodeEntry| {
            let name = e.name.to_lowercase();
            e.kind == EntryKind::File && (name == "readme" || name.starts_with("readme."))
        };
        self.entries
            .iter()
            .filter(found)
            .find(|e| is_markdown(&e.name))
            .or_else(|| self.entries.iter().find(found))
    }
}

pub const LARGEST_IMAGE: i64 = 5_000_000;

// Read from GitHub in full; not every field is shown.
#[allow(dead_code)]
#[derive(Clone, Default, Debug)]
pub struct CodeFile {
    pub size: i64,
    pub binary: bool,
    pub truncated: bool,
    pub text: Option<String>,
    pub image: Option<std::sync::Arc<Vec<u8>>>,
}

// Releases and Actions: these decode straight from the REST API.

#[derive(Clone, Default, Debug, Deserialize)]
pub struct User {
    pub login: String,
}

// Read from GitHub in full; not every field is shown.
#[allow(dead_code)]
#[derive(Clone, Debug, Deserialize)]
pub struct Asset {
    #[serde(default)]
    pub id: i64,
    pub name: String,
    pub size: i64,
    pub download_count: i64,
    pub browser_download_url: String,
    #[serde(default)]
    pub digest: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Release {
    pub id: i64,
    pub tag_name: String,
    pub name: Option<String>,
    pub body: Option<String>,
    pub draft: bool,
    pub prerelease: bool,
    pub created_at: Date,
    pub published_at: Option<Date>,
    pub html_url: String,
    pub author: Option<User>,
    #[serde(default)]
    pub assets: Vec<Asset>,
}

impl Release {
    pub fn title(&self) -> &str {
        self.name
            .as_deref()
            .filter(|n| !n.is_empty())
            .unwrap_or(&self.tag_name)
    }
}

/// The next patch after a version tag such as `v1.2.3`.
pub fn tag_after(tag: &str) -> Option<String> {
    let (prefix, rest) = tag.strip_prefix('v').map_or(("", tag), |r| ("v", r));
    let mut parts = rest.splitn(3, '.');
    let major: u64 = parts.next()?.parse().ok()?;
    let minor: u64 = parts.next()?.parse().ok()?;
    let patch: String = parts
        .next()?
        .chars()
        .take_while(char::is_ascii_digit)
        .collect();
    Some(format!(
        "{prefix}{major}.{minor}.{}",
        patch.parse::<u64>().ok()? + 1
    ))
}

pub fn is_valid_tag(tag: &str) -> bool {
    !tag.is_empty()
        && !tag.starts_with(['-', '/'])
        && !tag.ends_with(['/', '.'])
        && !tag.contains("..")
        && !tag
            .chars()
            .any(|c| c.is_whitespace() || "~^:?*[\\".contains(c))
}

#[derive(Clone, Debug, Serialize)]
pub struct NewRelease {
    pub tag_name: String,
    pub target_commitish: String,
    pub name: String,
    pub body: String,
    pub draft: bool,
    pub prerelease: bool,
    pub make_latest: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RunState {
    Success,
    Failure,
    Running,
    Queued,
    Cancelled,
    Skipped,
    Other,
}

impl RunState {
    pub fn of(status: &str, conclusion: Option<&str>) -> Self {
        match (status, conclusion) {
            ("completed", Some("success")) => Self::Success,
            ("completed", Some("failure" | "timed_out" | "startup_failure")) => Self::Failure,
            ("completed", Some("cancelled")) => Self::Cancelled,
            ("completed", Some("skipped")) => Self::Skipped,
            ("completed", _) => Self::Other,
            ("in_progress", _) => Self::Running,
            _ => Self::Queued,
        }
    }

    pub fn active(self) -> bool {
        matches!(self, Self::Running | Self::Queued)
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Success => "Success",
            Self::Failure => "Failed",
            Self::Running => "Running",
            Self::Queued => "Queued",
            Self::Cancelled => "Cancelled",
            Self::Skipped => "Skipped",
            Self::Other => "Done",
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct RepoRef {
    pub full_name: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Run {
    pub id: i64,
    pub name: Option<String>,
    pub display_title: String,
    pub run_number: i64,
    pub run_attempt: Option<i64>,
    pub event: String,
    pub status: Option<String>,
    pub conclusion: Option<String>,
    pub head_branch: Option<String>,
    pub head_sha: String,
    pub html_url: String,
    pub actor: Option<Login>,
    pub repository: RepoRef,
    pub created_at: Date,
    pub run_started_at: Option<Date>,
    pub updated_at: Date,
    pub workflow_id: Option<i64>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Login {
    pub login: String,
}

impl Run {
    pub fn repo(&self) -> &str {
        &self.repository.full_name
    }

    pub fn workflow(&self) -> &str {
        self.name.as_deref().unwrap_or("Workflow")
    }

    pub fn state(&self) -> RunState {
        RunState::of(
            self.status.as_deref().unwrap_or(""),
            self.conclusion.as_deref(),
        )
    }

    pub fn matches(&self, search: &str) -> bool {
        let search = search.to_lowercase();
        [
            self.display_title.as_str(),
            self.workflow(),
            self.repo(),
            self.head_branch.as_deref().unwrap_or(""),
            self.actor.as_ref().map_or("", |a| &a.login),
        ]
        .iter()
        .any(|s| s.to_lowercase().contains(&search))
    }
}

// Read from GitHub in full; not every field is shown.
#[allow(dead_code)]
#[derive(Clone, Debug, Deserialize)]
pub struct Step {
    pub number: i64,
    pub name: String,
    pub status: String,
    pub conclusion: Option<String>,
    pub started_at: Option<Date>,
    pub completed_at: Option<Date>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Job {
    pub id: i64,
    pub name: String,
    pub status: String,
    pub conclusion: Option<String>,
    pub started_at: Option<Date>,
    pub completed_at: Option<Date>,
    #[serde(default)]
    pub steps: Vec<Step>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Workflow {
    pub id: i64,
    pub name: String,
    pub path: String,
    pub state: String,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Artifact {
    pub id: i64,
    pub name: String,
    pub size_in_bytes: i64,
    pub expired: bool,
}

impl Artifact {
    /// Where its zip goes in `directory`, never over a file that is there.
    pub fn destination(&self, directory: &std::path::Path) -> std::path::PathBuf {
        let cleaned: String = self
            .name
            .chars()
            .map(|c| if "/:\\\n\r\0".contains(c) { '-' } else { c })
            .skip_while(|c| *c == '.' || c.is_whitespace())
            .take(120)
            .collect();
        let base = if cleaned.is_empty() {
            format!("artifact-{}", self.id)
        } else {
            cleaned
        };
        let mut path = directory.join(format!("{base}.zip"));
        let mut number = 2;
        while path.exists() {
            path = directory.join(format!("{base} {number}.zip"));
            number += 1;
        }
        path
    }
}

// Notifications

#[derive(Clone, Default, Debug, Serialize, Deserialize)]
pub struct Notification {
    pub id: String,
    pub unread: bool,
    pub reason: String,
    pub updated_at: Option<Date>,
    pub title: String,
    pub subject_type: String,
    pub subject_url: String,
    pub repo: String,
}

pub fn is_repository_name(name: &str) -> bool {
    let parts: Vec<&str> = name.split('/').collect();
    parts.len() == 2
        && parts.iter().all(|p| {
            !p.is_empty()
                && *p != "."
                && *p != ".."
                && p.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
        })
}

impl Notification {
    pub fn kind(&self) -> Option<ItemKind> {
        match self.subject_type.as_str() {
            "PullRequest" => Some(ItemKind::PullRequest),
            "Issue" => Some(ItemKind::Issue),
            _ => None,
        }
    }

    fn last(&self) -> &str {
        self.subject_url.rsplit('/').next().unwrap_or("")
    }

    pub fn number(&self) -> Option<i64> {
        self.kind()?;
        self.last().parse().ok()
    }

    pub fn reference(&self) -> String {
        self.number()
            .map_or_else(|| self.repo.clone(), |n| format!("{} #{n}", self.repo))
    }

    pub fn web_url(&self) -> Option<String> {
        if !is_repository_name(&self.repo) {
            return None;
        }
        let last = self.last();
        let suffix = match self.subject_type.as_str() {
            "PullRequest" => self
                .number()
                .map_or("/pulls".into(), |n| format!("/pull/{n}")),
            "Issue" => self
                .number()
                .map_or("/issues".into(), |n| format!("/issues/{n}")),
            "Commit" if !last.is_empty() && last.chars().all(|c| c.is_ascii_hexdigit()) => {
                format!("/commit/{last}")
            }
            "Release" => "/releases".into(),
            "Discussion" => "/discussions".into(),
            "CheckSuite" | "WorkflowRun" => "/actions".into(),
            "RepositoryVulnerabilityAlert" | "RepositoryDependabotAlertsThread" => {
                "/security".into()
            }
            "RepositoryInvitation" => "/invitations".into(),
            _ => String::new(),
        };
        Some(format!(
            "https://{}/{}{suffix}",
            crate::github::web_host(),
            self.repo
        ))
    }

    pub fn type_name(&self) -> &str {
        match self.subject_type.as_str() {
            "PullRequest" => "Pull request",
            "CheckSuite" | "WorkflowRun" => "Workflow run",
            "RepositoryVulnerabilityAlert" | "RepositoryDependabotAlertsThread" => "Security alert",
            "RepositoryInvitation" => "Invitation",
            other => other,
        }
    }

    pub fn reason_name(&self) -> String {
        match self.reason.as_str() {
            "approval_requested" => "Approval requested",
            "assign" => "Assigned",
            "author" => "Author",
            "ci_activity" => "CI activity",
            "comment" => "Commented",
            "invitation" => "Invitation",
            "manual" => "Subscribed",
            "mention" => "Mentioned",
            "review_requested" => "Review requested",
            "security_alert" => "Security alert",
            "state_change" => "State changed",
            "subscribed" => "Watching",
            "team_mention" => "Team mentioned",
            other => return other.replace('_', " "),
        }
        .into()
    }

    pub fn alertable(&self) -> bool {
        matches!(
            self.reason.as_str(),
            "mention" | "team_mention" | "review_requested"
        )
    }

    pub fn matches(&self, search: &str) -> bool {
        let search = search.to_lowercase();
        [
            &self.title,
            &self.reference(),
            &self.reason_name(),
            &self.type_name().to_string(),
        ]
        .iter()
        .any(|s| s.to_lowercase().contains(&search))
    }
}

pub const REASON_FILTERS: [(&str, &[&str]); 9] = [
    ("All Reasons", &[]),
    ("Mentions", &["mention", "team_mention"]),
    ("Review Requested", &["review_requested"]),
    ("Assigned", &["assign"]),
    ("CI Activity", &["ci_activity"]),
    ("Comments", &["comment"]),
    ("Created by Me", &["author"]),
    ("Subscribed", &["subscribed", "manual"]),
    ("Other", &[]),
];

pub fn reason_matches(filter: usize, reason: &str) -> bool {
    match filter {
        0 => true,
        8 => !REASON_FILTERS.iter().any(|f| f.1.contains(&reason)),
        n => REASON_FILTERS[n].1.contains(&reason),
    }
}

/// Percent-encodes everything but letters, digits, `-._~` and the characters in `keep`.
pub fn escape(text: &str, keep: &str) -> String {
    let mut out = String::new();
    for b in text.bytes() {
        if b.is_ascii_alphanumeric()
            || b"-._~".contains(&b)
            || (b.is_ascii() && keep.contains(b as char))
        {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

// Editing, history and new issues

/// What the viewer may do beyond what the detail query says.
#[derive(Clone, Default, Debug)]
pub struct Extras {
    pub can_write: bool,
    /// The finished branch that can be deleted: its id and name.
    pub branch: Option<(String, String)>,
}

/// GitHub changes each kind of comment in its own way.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum CommentKind {
    Talk,
    Review,
    Line,
}

#[derive(Clone, Default, Debug)]
pub struct Commit {
    pub parents: Vec<String>,
    pub sha: String,
    pub headline: String,
    pub author: String,
    pub date: Option<Date>,
}

#[derive(Clone, Default, Debug)]
pub struct CommitDetail {
    pub commit: Commit,
    pub message: String,
    pub additions: i64,
    pub deletions: i64,
    pub files: Vec<ChangedFile>,
}

pub const HISTORY_PAGE: usize = 50;

#[derive(Clone, Default, Debug)]
pub struct IssueForm {
    /// Name and colour.
    pub labels: Vec<(String, String)>,
    pub assignees: Vec<String>,
    /// Number and title.
    pub milestones: Vec<(i64, String)>,
    pub templates: Vec<IssueTemplate>,
}

#[derive(Clone, Default, Debug)]
pub struct IssueTemplate {
    pub name: String,
    pub title: String,
    pub body: String,
    pub labels: Vec<String>,
    pub assignees: Vec<String>,
}

#[derive(Clone, Default, Debug, Serialize)]
pub struct NewIssue {
    pub title: String,
    pub body: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub labels: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub assignees: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub milestone: Option<i64>,
}

/// The replacement a comment proposes for the lines it is on. An empty one removes them.
pub fn suggestion_in(body: &str) -> Option<String> {
    let mut lines = body.lines();
    let fence = loop {
        let line = lines.next()?.trim_start();
        let fence: String = line
            .chars()
            .take_while(|c| *c == '`' || *c == '~')
            .collect();
        if fence.len() >= 3 && line[fence.len()..].trim() == "suggestion" {
            break fence;
        }
    };
    let mut inside = String::new();
    for line in lines {
        if line.trim() == fence {
            return Some(inside);
        }
        inside.push_str(line);
        inside.push('\n');
    }
    None
}

/// `file` with lines `start` to `end`, counted from 1, replaced, keeping its line endings.
pub fn replace_lines(file: &str, start: i64, end: i64, replacement: &str) -> Option<String> {
    let lines: Vec<&str> = file.split_inclusive('\n').collect();
    let (start, end) = (usize::try_from(start).ok()?, usize::try_from(end).ok()?);
    if start == 0 || start > end || end > lines.len() {
        return None;
    }
    let newline = if file.contains("\r\n") { "\r\n" } else { "\n" };
    let mut fresh: String = replacement.lines().flat_map(|l| [l, newline]).collect();
    // A file that didn't end in a newline still doesn't.
    if end == lines.len() && !file.ends_with('\n') {
        fresh.truncate(fresh.len().saturating_sub(newline.len()));
    }
    Some([lines[..start - 1].concat(), fresh, lines[end..].concat()].concat())
}

pub fn base64(data: &[u8]) -> String {
    const LETTERS: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(data.len().div_ceil(3) * 4);
    for chunk in data.chunks(3) {
        let n = chunk
            .iter()
            .enumerate()
            .fold(0u32, |n, (i, b)| n | u32::from(*b) << (16 - 8 * i));
        for i in 0..4 {
            if i <= chunk.len() {
                out.push(LETTERS[(n >> (18 - 6 * i) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

#[cfg(test)]
mod everyday_tests {
    use super::*;

    #[test]
    fn reads_a_suggestion() {
        let body = "Try this:\n```suggestion\nlet a = 1;\n```\nthanks";
        assert_eq!(suggestion_in(body).as_deref(), Some("let a = 1;\n"));
        assert_eq!(suggestion_in("````suggestion\n````").as_deref(), Some(""));
        assert_eq!(suggestion_in("```rust\nlet a = 1;\n```"), None);
        assert_eq!(suggestion_in("```suggestion\nunclosed"), None);
    }

    #[test]
    fn replaces_lines() {
        assert_eq!(
            replace_lines("a\nb\nc\n", 2, 2, "B\n").unwrap(),
            "a\nB\nc\n"
        );
        assert_eq!(
            replace_lines("a\r\nb\r\n", 1, 1, "A\n").unwrap(),
            "A\r\nb\r\n"
        );
        assert_eq!(replace_lines("a\nb", 2, 2, "B\n").unwrap(), "a\nB");
        assert_eq!(replace_lines("a\nb\nc\n", 1, 2, "").unwrap(), "c\n");
        assert_eq!(replace_lines("a\n", 2, 2, "x\n"), None);
    }

    #[test]
    fn encodes_base64() {
        assert_eq!(base64(b""), "");
        assert_eq!(base64(b"f"), "Zg==");
        assert_eq!(base64(b"fo"), "Zm8=");
        assert_eq!(base64(b"foobar"), "Zm9vYmFy");
    }
}

pub fn unbase64(text: &str) -> Option<Vec<u8>> {
    let (mut out, mut held, mut bits) = (Vec::new(), 0u32, 0);
    for letter in text
        .bytes()
        .filter(|b| !b.is_ascii_whitespace() && *b != b'=')
    {
        let value = match letter {
            b'A'..=b'Z' => letter - b'A',
            b'a'..=b'z' => letter - b'a' + 26,
            b'0'..=b'9' => letter - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => return None,
        };
        held = (held << 6 | u32::from(value)) & 0xffffff;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((held >> bits) as u8);
        }
    }
    Some(out)
}

#[cfg(test)]
mod unbase64_tests {
    use super::*;

    #[test]
    fn decodes_what_was_encoded() {
        let all: Vec<u8> = (0..=255).collect();
        assert_eq!(unbase64(&base64(&all)).unwrap(), all);
        assert_eq!(unbase64("Zg==").unwrap(), b"f");
        assert_eq!(unbase64("!"), None);
    }
}

#[derive(Clone, Debug)]
pub struct JobLog {
    pub tail: String,
    pub failures: String,
    pub earlier: usize,
}
impl JobLog {
    pub fn new(text: &str) -> Self {
        let lines: Vec<_> = text.lines().collect();
        let earlier = lines.len().saturating_sub(1500);
        Self {
            tail: lines[earlier..].join("\n"),
            failures: error_lines(text),
            earlier,
        }
    }
}
fn error_lines(text: &str) -> String {
    let lines: Vec<_> = text.lines().collect();
    let mut out = String::new();
    let mut end = 0;
    for (i, line) in lines.iter().enumerate() {
        let lower = line.to_ascii_lowercase();
        if [
            "##[error]",
            "error:",
            "fatal:",
            "failed",
            "panic",
            "exit code ",
        ]
        .iter()
        .any(|p| lower.contains(p))
        {
            let start = i.saturating_sub(3).max(end);
            if start > end {
                out.push_str("…\n");
            }
            end = (i + 4).min(lines.len());
            for (j, l) in lines[start..end].iter().enumerate() {
                out.push_str(&format!("{}  {l}\n", start + j + 1));
            }
            if out.len() > 60000 {
                out.push_str("More errors in the full log.");
                break;
            }
        }
    }
    if out.is_empty() {
        "No failure markers in the available log.".into()
    } else {
        out
    }
}
#[cfg(test)]
mod log_tests {
    use super::error_lines;
    #[test]
    fn early_error() {
        assert!(
            error_lines(&format!("before\n##[error]bad\n{}", "ok\n".repeat(600)))
                .contains("2  ##[error]bad")
        );
    }
}
