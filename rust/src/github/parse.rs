//! GraphQL answers turned into the app's models.

use crate::model::*;
use serde_json::Value;

pub fn text(v: &Value) -> String {
    v.as_str().unwrap_or_default().to_string()
}

pub fn opt(v: &Value) -> Option<String> {
    v.as_str().map(str::to_string)
}

pub fn int(v: &Value) -> i64 {
    v.as_i64().unwrap_or_default()
}

pub fn flag(v: &Value) -> bool {
    v.as_bool().unwrap_or_default()
}

pub fn date(v: &Value) -> Option<Date> {
    v.as_str()?.parse().ok()
}

/// The entries of a `{ nodes: [...] }`, without the ones GitHub withheld.
pub fn nodes(v: &Value) -> impl Iterator<Item = &Value> {
    v["nodes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|n| !n.is_null())
}

/// The cursor of the following page, if there is one.
pub fn next(v: &Value) -> Option<String> {
    flag(&v["pageInfo"]["hasNextPage"]).then(|| text(&v["pageInfo"]["endCursor"]))
}

/// Where GitHub said each person's picture is. Bots' can't be told from their names.
static PICTURES: std::sync::LazyLock<std::sync::Mutex<std::collections::HashMap<String, String>>> =
    std::sync::LazyLock::new(Default::default);

pub fn picture_url(login: &str) -> Option<String> {
    PICTURES.lock().unwrap().get(login).cloned()
}

pub fn author(v: &Value) -> String {
    let login = v["login"].as_str().unwrap_or("ghost");
    if let Some(url) = v["avatarUrl"].as_str() {
        if url.starts_with("https://avatars.githubusercontent.com/") {
            PICTURES.lock().unwrap().insert(login.into(), url.into());
        }
    }
    login.to_string()
}

pub fn label(v: &Value) -> Label {
    Label {
        name: text(&v["name"]),
        color: text(&v["color"]),
    }
}

pub fn item(v: &Value) -> Option<WorkItem> {
    let id = opt(&v["id"])?;
    let title = opt(&v["title"])?;
    let repository = &v["repository"];
    let allowed = |key: &str| repository[key].as_bool().unwrap_or(true);
    let merge_methods = [
        (MergeMethod::Merge, "mergeCommitAllowed"),
        (MergeMethod::Squash, "squashMergeAllowed"),
        (MergeMethod::Rebase, "rebaseMergeAllowed"),
    ]
    .into_iter()
    .filter(|(_, key)| allowed(key))
    .map(|(method, _)| method)
    .collect();
    let commits = &v["commits"];
    Some(WorkItem {
        id,
        title,
        kind: match v["__typename"].as_str() {
            Some("PullRequest") => ItemKind::PullRequest,
            Some("DraftIssue") => ItemKind::Draft,
            _ => ItemKind::Issue,
        },
        number: int(&v["number"]),
        body: text(&v["body"]),
        url: text(&v["url"]),
        repo: text(&repository["nameWithOwner"]),
        author: author(&v["author"]),
        assignees: nodes(&v["assignees"]).map(author).collect(),
        state: match v["state"].as_str().or_else(|| v["issueState"].as_str()) {
            Some("CLOSED") => ItemState::Closed,
            Some("MERGED") => ItemState::Merged,
            _ => ItemState::Open,
        },
        updated_at: date(&v["updatedAt"]),
        comment_count: int(&v["comments"]["totalCount"]),
        labels: nodes(&v["labels"]).map(label).collect(),
        is_draft: flag(&v["isDraft"]),
        mergeable: v["mergeable"].as_str().unwrap_or("UNKNOWN").into(),
        additions: int(&v["additions"]),
        deletions: int(&v["deletions"]),
        head_sha: opt(&v["headRefOid"]),
        commit_count: commits["totalCount"].as_i64(),
        merge_methods,
        head_branch: opt(&v["headRefName"]),
        base_branch: opt(&v["baseRefName"]),
        ci: CiStatus::rollup(
            nodes(commits)
                .next()
                .and_then(|n| n["commit"]["statusCheckRollup"]["state"].as_str()),
        ),
        review: match v["reviewDecision"].as_str() {
            Some("APPROVED") => ReviewStatus::Approved,
            Some("CHANGES_REQUESTED") => ReviewStatus::ChangesRequested,
            Some("REVIEW_REQUIRED") => ReviewStatus::ReviewRequired,
            _ => ReviewStatus::None,
        },
    })
}

pub fn items(v: &Value) -> Vec<WorkItem> {
    nodes(v).filter_map(item).collect()
}

pub fn repo(v: &Value) -> Option<Repo> {
    Some(Repo {
        via_cli: false,
        viewer_permission: opt(&v["viewerPermission"]),
        viewer_can_create_issues: v["viewerCanCreateIssues"].as_bool(),
        id: opt(&v["id"])?,
        full_name: text(&v["nameWithOwner"]),
        description: text(&v["description"]),
        url: text(&v["url"]),
        private: flag(&v["isPrivate"]),
        fork: flag(&v["isFork"]),
        archived: flag(&v["isArchived"]),
        stars: int(&v["stargazerCount"]),
        forks: int(&v["forkCount"]),
        open_prs: int(&v["pullRequests"]["totalCount"]),
        open_issues: int(&v["issues"]["totalCount"]),
        language: opt(&v["primaryLanguage"]["name"]),
        language_color: opt(&v["primaryLanguage"]["color"]),
        default_branch: opt(&v["defaultBranchRef"]["name"]),
        pushed_at: date(&v["pushedAt"]),
    })
}

pub fn project(v: &Value) -> Option<Project> {
    Some(Project {
        id: opt(&v["id"])?,
        number: int(&v["number"]),
        title: text(&v["title"]),
        summary: text(&v["shortDescription"]),
        owner: text(&v["owner"]["login"]),
        url: text(&v["url"]),
        closed: flag(&v["closed"]),
        item_count: int(&v["items"]["totalCount"]),
        updated_at: date(&v["updatedAt"]),
    })
}

pub fn commit(v: &Value) -> Option<CommitSummary> {
    Some(CommitSummary {
        oid: opt(&v["oid"])?,
        headline: text(&v["messageHeadline"]),
        author: v["author"]["user"]["login"]
            .as_str()
            .or_else(|| v["author"]["name"].as_str())
            .unwrap_or("ghost")
            .into(),
        date: date(&v["committedDate"]),
    })
}

#[test]
fn repository_permissions_distinguish_issues_from_push_access() {
    for (role, push) in [
        ("READ", false),
        ("TRIAGE", false),
        ("WRITE", true),
        ("MAINTAIN", true),
        ("ADMIN", true),
    ] {
        let mut r = repo(
            &serde_json::json!({"id":"repo","viewerPermission":role,"viewerCanCreateIssues":true}),
        )
        .unwrap();
        r.via_cli = true;
        assert_eq!(r.can_push(), push);
        assert!(r.can_open_issue());
        r.viewer_can_create_issues = Some(false);
        assert!(!r.can_open_issue());
        r.archived = true;
        assert!(!r.can_push());
    }
}

#[test]
fn issue_assignees_are_searchable_and_independent_of_author() {
    let mut data = serde_json::json!({
        "id":"i1","title":"A task","author":{"login":"writer"},
        "assignees":{"nodes":[]}
    });
    assert!(item(&data).unwrap().assignees.is_empty());
    data["assignees"]["nodes"] = serde_json::json!([{"login":"Alice"},{"login":"Bob"}]);
    let issue = item(&data).unwrap();
    assert_eq!(issue.assignees, ["Alice", "Bob"]);
    assert!(issue.matches("@bob"));
    assert!(!issue.matches("@writer"));
}
