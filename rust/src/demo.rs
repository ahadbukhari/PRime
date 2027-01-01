//! `--demo`: invented repositories and pull requests, with nothing sent to GitHub.

use crate::app::state::{HistoryKey, Load, RunData, Scope};
use crate::app::Main;
use crate::model::*;
use chrono::{Duration, Utc};
use std::collections::HashMap;

const REPOS: [&str; 3] = ["octocat/rocket", "octocat/atlas", "lumen-labs/beacon"];

fn hours(n: i64) -> Option<Date> {
    Some(Utc::now() - Duration::hours(n))
}

fn item(number: i64, kind: ItemKind, repo: &str, title: &str, author: &str, age: i64) -> WorkItem {
    let path = if kind == ItemKind::Issue {
        "issues"
    } else {
        "pull"
    };
    WorkItem {
        id: format!("demo-{repo}-{number}"),
        kind,
        number,
        title: title.into(),
        url: format!("https://github.com/{repo}/{path}/{number}"),
        repo: repo.into(),
        author: author.into(),
        updated_at: hours(age),
        comment_count: number % 5,
        head_sha: (kind == ItemKind::PullRequest)
            .then(|| "4f2a9c1d8e7b6a5f4c3d2e1f0a9b8c7d6e5f4a3b".into()),
        head_branch: (kind == ItemKind::PullRequest).then(|| "feature/retry-backoff".into()),
        base_branch: (kind == ItemKind::PullRequest).then(|| "main".into()),
        merge_methods: MergeMethod::ALL.to_vec(),
        mergeable: "MERGEABLE".into(),
        additions: 42 + number % 90,
        deletions: 7 + number % 20,
        commit_count: Some(3),
        ..WorkItem::default()
    }
}

fn labelled(mut item: WorkItem, name: &str, color: &str) -> WorkItem {
    item.labels.push(Label {
        name: name.into(),
        color: color.into(),
    });
    item
}

fn pulls() -> Vec<(PrFilter, Vec<WorkItem>)> {
    let pr = |n, repo, title, author, age| item(n, ItemKind::PullRequest, repo, title, author, age);
    let mut retry = labelled(
        pr(
            128,
            REPOS[0],
            "Retry failed uploads with backoff",
            "mona",
            2,
        ),
        "enhancement",
        "a2eeef",
    );
    retry.ci = CiStatus::Success;
    retry.review = ReviewStatus::ReviewRequired;
    let mut cache = labelled(
        pr(57, REPOS[1], "Cache tiles on disk", "hubot", 6),
        "performance",
        "fbca04",
    );
    cache.ci = CiStatus::Failure;
    let mut login = pr(
        131,
        REPOS[0],
        "Fix the sign-in redirect loop",
        "octocat",
        20,
    );
    login.ci = CiStatus::Pending;
    login.review = ReviewStatus::Approved;
    let mut docs = pr(12, REPOS[2], "Document the webhook payloads", "octocat", 50);
    docs.is_draft = true;
    vec![
        (
            PrFilter::ReviewRequested,
            vec![retry.clone(), cache.clone()],
        ),
        (PrFilter::Created, vec![login.clone(), docs.clone()]),
        (PrFilter::Assigned, vec![login.clone()]),
        (
            PrFilter::MyRepos,
            vec![retry.clone(), cache.clone(), login.clone()],
        ),
        (PrFilter::Involved, vec![retry, cache, login, docs]),
    ]
}

fn issues() -> Vec<WorkItem> {
    let issue = |n, repo, title, author, age| item(n, ItemKind::Issue, repo, title, author, age);
    vec![
        labelled(
            issue(
                119,
                REPOS[0],
                "Uploads stall on slow connections",
                "mona",
                4,
            ),
            "bug",
            "d73a4a",
        ),
        issue(61, REPOS[1], "Add a dark map style", "hubot", 30),
        labelled(
            issue(
                9,
                REPOS[2],
                "Beacon drops events after midnight UTC",
                "defunkt",
                70,
            ),
            "bug",
            "d73a4a",
        ),
    ]
}

fn repos() -> Vec<Repo> {
    let data = [
        (
            REPOS[0],
            "Upload anything, anywhere",
            "Rust",
            "#dea584",
            214,
            3,
            1,
        ),
        (
            REPOS[1],
            "Maps that work offline",
            "Swift",
            "#F05138",
            98,
            1,
            1,
        ),
        (
            REPOS[2],
            "Events from your services",
            "TypeScript",
            "#3178c6",
            12,
            1,
            1,
        ),
    ];
    data.iter()
        .enumerate()
        .map(
            |(i, &(name, about, language, color, stars, prs, issues))| Repo {
                id: format!("repo-{i}"),
                full_name: name.into(),
                description: about.into(),
                url: format!("https://github.com/{name}"),
                private: i == 2,
                stars,
                open_prs: prs,
                open_issues: issues,
                language: Some(language.into()),
                language_color: Some(color.into()),
                default_branch: Some("main".into()),
                pushed_at: hours(i as i64 * 9 + 1),
                ..Repo::default()
            },
        )
        .collect()
}

fn run(
    id: i64,
    repo: &str,
    name: &str,
    title: &str,
    status: &str,
    conclusion: Option<&str>,
    age: i64,
) -> Run {
    Run {
        id,
        name: Some(name.into()),
        display_title: title.into(),
        run_number: id % 500,
        run_attempt: Some(1),
        event: "push".into(),
        status: Some(status.into()),
        conclusion: conclusion.map(Into::into),
        head_branch: Some("main".into()),
        head_sha: "4f2a9c1d8e7b6a5f4c3d2e1f0a9b8c7d6e5f4a3b".into(),
        html_url: format!("https://github.com/{repo}/actions"),
        actor: Some(Login {
            login: "octocat".into(),
        }),
        repository: RepoRef {
            full_name: repo.into(),
        },
        created_at: hours(age).unwrap_or_else(Utc::now),
        run_started_at: hours(age),
        updated_at: Utc::now() - Duration::hours(age) + Duration::seconds(192),
        workflow_id: Some(if name == "CI" { 1 } else { 2 }),
    }
}

fn runs() -> Vec<Run> {
    vec![
        run(
            901,
            REPOS[1],
            "CI",
            "Cache tiles on disk",
            "completed",
            Some("failure"),
            6,
        ),
        run(
            902,
            REPOS[0],
            "CI",
            "Retry failed uploads with backoff",
            "completed",
            Some("success"),
            2,
        ),
        run(903, REPOS[0], "Release", "v2.3.0", "in_progress", None, 1),
        run(
            904,
            REPOS[2],
            "CI",
            "Document the webhook payloads",
            "completed",
            Some("success"),
            50,
        ),
    ]
}

fn notifications() -> Vec<Notification> {
    let note =
        |id: &str, unread, reason: &str, title: &str, kind: &str, repo: &str, number: i64, age| {
            Notification {
                id: id.into(),
                unread,
                reason: reason.into(),
                updated_at: hours(age),
                title: title.into(),
                subject_type: kind.into(),
                subject_url: format!("https://api.github.com/repos/{repo}/pulls/{number}"),
                repo: repo.into(),
            }
        };
    vec![
        note(
            "n1",
            true,
            "review_requested",
            "Retry failed uploads with backoff",
            "PullRequest",
            REPOS[0],
            128,
            2,
        ),
        note(
            "n2",
            true,
            "mention",
            "Uploads stall on slow connections",
            "Issue",
            REPOS[0],
            119,
            4,
        ),
        note(
            "n3",
            false,
            "ci_activity",
            "Cache tiles on disk",
            "PullRequest",
            REPOS[1],
            57,
            6,
        ),
        note(
            "n4",
            false,
            "subscribed",
            "v2.2.0",
            "Release",
            REPOS[0],
            0,
            100,
        ),
    ]
}

const PATCH: &str = r#"@@ -1,9 +1,16 @@
 use std::time::Duration;

-/// Sends a file once.
-pub fn upload(path: &str) -> Result<(), Error> {
-    send(path)
+/// Sends a file, trying again when the network drops.
+pub fn upload(path: &str, attempts: u32) -> Result<(), Error> {
+    let mut wait = Duration::from_millis(200);
+    for _ in 1..attempts {
+        if send(path).is_ok() {
+            return Ok(());
+        }
+        std::thread::sleep(wait);
+        wait *= 2;
+    }
+    send(path)
 }

 fn send(path: &str) -> Result<(), Error> {"#;

pub fn detail(item: &WorkItem) -> ItemDetail {
    let comment = |id: &str, author: &str, body: &str, age| Comment {
        id: format!("{}-{id}", item.id),
        author: author.into(),
        body: body.into(),
        created_at: hours(age),
        url: item.url.clone(),
        ..Comment::default()
    };
    let is_pr = item.kind == ItemKind::PullRequest;
    let mut opening = comment(
        "opening",
        &item.author,
        "Uploads failed outright when the network dropped for a moment.\n\n- waits 200 ms, then twice as long\n- gives up after the last attempt\n\n`attempts` is chosen by the caller.",
        item.number % 40 + 5,
    );
    opening.association = Some("CONTRIBUTOR".into());
    opening.reactions = vec![Reaction {
        content: "ROCKET".into(),
        count: 2,
        mine: false,
    }];
    let mut timeline = Vec::new();
    let mut files = Vec::new();
    let mut viewed = HashMap::new();
    if is_pr {
        timeline.push(Entry::Commit(CommitEntry {
            id: "c1".into(),
            sha: "4f2a9c1".into(),
            headline: "Retry uploads with exponential backoff".into(),
            author: item.author.clone(),
            date: hours(8),
            url: item.url.clone(),
            status: item.ci,
        }));
        let thread = ReviewThread {
            id: format!("{}-thread", item.id),
            path: "src/upload.rs".into(),
            line: Some(10),
            side: Side::Right,
            can_reply: true,
            can_resolve: true,
            diff_hunk: "+        std::thread::sleep(wait);\n+        wait *= 2;".into(),
            comments: vec![comment(
                "t1",
                "hubot",
                "Should the wait have an upper limit?\n\n```suggestion\n        wait = (wait * 2).min(Duration::from_secs(5));\n```",
                3,
            )],
            ..ReviewThread::default()
        };
        let mut review = comment(
            "review",
            "hubot",
            "Looks good, with one question about the wait.",
            3,
        );
        review.review_state = Some("COMMENTED".into());
        review.threads = vec![thread];
        timeline.push(Entry::Comment(review));
        files.push(ChangedFile {
            filename: "src/upload.rs".into(),
            status: "modified".into(),
            additions: 11,
            deletions: 3,
            patch: Some(PATCH.into()),
            previous_filename: None,
        });
        files.push(ChangedFile {
            filename: "docs/uploads.md".into(),
            status: "added".into(),
            additions: 3,
            deletions: 0,
            patch: Some("@@ -0,0 +1,3 @@\n+# Uploads\n+\n+A failed upload is tried again.".into()),
            previous_filename: None,
        });
        viewed.insert("src/upload.rs".into(), "UNVIEWED".into());
        viewed.insert("docs/uploads.md".into(), "VIEWED".into());
    } else {
        timeline.push(Entry::Comment(comment(
            "first",
            "octocat",
            "I can reproduce this on a throttled connection.",
            3,
        )));
    }
    timeline.push(Entry::Event(Event {
        id: "e1".into(),
        kind: "LabeledEvent".into(),
        label: Some(Label {
            name: "enhancement".into(),
            color: "a2eeef".into(),
        }),
        text: "added a label".into(),
        actor: "octocat".into(),
        date: hours(1),
        url: String::new(),
    }));
    let status = if item.ci == CiStatus::None {
        CiStatus::Success
    } else {
        item.ci
    };
    ItemDetail {
        item: item.clone(),
        opening,
        timeline,
        total_files: files.len() as i64,
        files,
        viewed: is_pr.then_some(viewed),
        reviewers: if is_pr {
            vec![Reviewer {
                login: "hubot".into(),
                state: "COMMENTED".into(),
                request_id: "hubot".into(),
            }]
        } else {
            Vec::new()
        },
        assignees: vec!["octocat".into()],
        participants: vec![item.author.clone(), "hubot".into()],
        checks: if is_pr {
            ["Build", "Test"]
                .iter()
                .map(|name| Check {
                    name: (*name).into(),
                    status: if *name == "Test" {
                        status
                    } else {
                        CiStatus::Success
                    },
                    outcome: match status {
                        CiStatus::Failure if *name == "Test" => "Failed",
                        CiStatus::Pending if *name == "Test" => "Running",
                        _ => "Passed",
                    }
                    .into(),
                    url: String::new(),
                })
                .collect()
        } else {
            Vec::new()
        },
        management: Management {
            can_edit_title: true,
            can_request_reviews: is_pr,
            can_assign: true,
            can_label: true,
            can_convert_to_draft: is_pr && !item.is_draft,
            can_mark_ready: item.is_draft,
            can_update_branch: is_pr,
            can_enable_auto_merge: is_pr,
            ..Management::default()
        },
        extras: Extras {
            can_write: true,
            branch: (item.state != ItemState::Open && is_pr)
                .then(|| ("demo".into(), "retry-uploads".into())),
        },
        ..ItemDetail::default()
    }
}

pub fn issue_form() -> IssueForm {
    IssueForm {
        labels: vec![
            ("bug".into(), "d73a4a".into()),
            ("docs".into(), "0075ca".into()),
        ],
        assignees: vec!["octocat".into(), "hubot".into()],
        milestones: vec![(1, "3.0".into())],
        templates: vec![IssueTemplate {
            name: "Bug report".into(),
            title: "Bug: ".into(),
            body: "### What happened\n\n### What you expected".into(),
            labels: vec!["bug".into()],
            assignees: Vec::new(),
        }],
    }
}

fn history_of() -> Vec<Commit> {
    [
        (
            "4f2a9c1d8e7b",
            "Retry uploads with exponential backoff",
            "mona",
            8,
        ),
        ("9b3d5e20aa14", "Describe the retry settings", "hubot", 30),
        ("1c7f0a9b2d33", "Release 2.3.0", "octocat", 80),
    ]
    .into_iter()
    .map(|(sha, headline, author, age)| Commit {
        parents: match sha {
            "4f2a9c1d8e7b" => vec!["9b3d5e20aa14".into(), "1c7f0a9b2d33".into()],
            "9b3d5e20aa14" => vec!["1c7f0a9b2d33".into()],
            _ => vec![],
        },
        sha: sha.into(),
        headline: headline.into(),
        author: author.into(),
        date: hours(age),
    })
    .collect()
}

fn listing(path: &str) -> Listing {
    let entry = |name: &str, kind| CodeEntry {
        name: name.into(),
        path: if path.is_empty() {
            name.into()
        } else {
            format!("{path}/{name}")
        },
        kind,
    };
    let entries = match path {
        "" => vec![
            entry("docs", EntryKind::Folder),
            entry("src", EntryKind::Folder),
            entry("Cargo.toml", EntryKind::File),
            entry("README.md", EntryKind::File),
        ],
        "src" => vec![entry("upload.rs", EntryKind::File)],
        _ => vec![entry("uploads.md", EntryKind::File)],
    };
    let commit = CommitSummary {
        oid: "4f2a9c1d8e7b".into(),
        headline: "Retry uploads with exponential backoff".into(),
        author: "mona".into(),
        date: hours(8),
    };
    Listing {
        commits: entries
            .iter()
            .map(|e| (e.path.clone(), commit.clone()))
            .collect(),
        readme: path.is_empty().then(|| {
            "# Rocket\n\nUpload anything, anywhere.\n\n```rust\nupload(\"photo.png\", 3)?;\n```"
                .into()
        }),
        entries,
        head: commit.oid.clone(),
        latest: Some(commit),
        commit_count: 318,
    }
}

fn releases(repo: &str) -> Vec<Release> {
    let release = |id, tag: &str, draft, age| Release {
        id,
        tag_name: tag.into(),
        name: None,
        body: Some("### Changes\n- Faster uploads\n- Fewer retries on success".into()),
        draft,
        prerelease: false,
        created_at: hours(age).unwrap_or_else(Utc::now),
        published_at: if draft { None } else { hours(age) },
        html_url: format!("https://github.com/{repo}/releases"),
        author: Some(User {
            login: "octocat".into(),
        }),
        assets: vec![Asset {
            id: 1,
            name: "rocket-macos.dmg".into(),
            size: 8_400_000,
            download_count: 1204,
            browser_download_url: format!("https://github.com/{repo}/releases"),
            digest: None,
        }],
    };
    vec![
        release(2, "v2.3.0", true, 1),
        release(1, "v2.2.0", false, 100),
    ]
}

fn run_data(run: &Run) -> RunData {
    let failed = run.state() == RunState::Failure;
    let step = |number, name: &str, conclusion: &str| Step {
        number,
        name: name.into(),
        status: "completed".into(),
        conclusion: Some(conclusion.into()),
        started_at: hours(2),
        completed_at: hours(2).map(|d| d + Duration::seconds(number * 11)),
    };
    let job = |id, name: &str, conclusion: &str| Job {
        id,
        name: name.into(),
        status: "completed".into(),
        conclusion: Some(conclusion.into()),
        started_at: hours(2),
        completed_at: hours(2).map(|d| d + Duration::seconds(96)),
        steps: vec![
            step(1, "Set up job", "success"),
            step(2, "Run tests", conclusion),
        ],
    };
    let jobs = vec![
        job(run.id * 10, "Build", "success"),
        job(
            run.id * 10 + 1,
            "Test",
            if failed { "failure" } else { "success" },
        ),
    ];
    let log = "Running 15 tests\ntest upload::retries ... ok\ntest upload::gives_up ... ok\n\ntest result: ok.";
    RunData {
        run: Some(run.clone()),
        logs: jobs
            .iter()
            .map(|j| (j.id, Load::ready(JobLog::new(if j.conclusion.as_deref()==Some("failure"){"Run tests\n##[error]failed to upload artifact\nProcess exited with exit code 1"}else{log}))))
            .collect(),
        jobs: Load::ready(jobs),
        artifacts: Load::ready(vec![Artifact {
            id: 1,
            name: "test-report".into(),
            size_in_bytes: 48_213,
            expired: false,
        }]),
        open_job: None,
    }
}

fn board(id: &str, cards: &[WorkItem]) -> ProjectBoard {
    let column = |id: &str, name: &str, color: &str| StatusOption {
        id: id.into(),
        name: name.into(),
        color: color.into(),
    };
    let columns = vec![
        column("todo", "Todo", "GREEN"),
        column("doing", "In Progress", "YELLOW"),
        column("done", "Done", "PURPLE"),
    ];
    let status = ["todo", "doing", "todo", "done", "doing", "todo"];
    ProjectBoard {
        project_id: id.into(),
        status_field: Some("status".into()),
        columns,
        cards: cards
            .iter()
            .enumerate()
            .map(|(i, item)| ProjectCard {
                id: format!("card-{i}"),
                status: Some(status[i % status.len()].into()),
                item: item.clone(),
            })
            .collect(),
    }
}

pub fn load(main: &mut Main) {
    main.demo = true;
    main.signed_in = true;
    main.starting = false;
    // Drafts written for real pull requests stay out of the demo.
    main.drafts.clear();
    let store = &mut main.store;
    store.viewer = Some(Viewer {
        login: "octocat".into(),
        name: Some("The Octocat".into()),
    });
    for (filter, items) in pulls() {
        let total = items.len() as i64;
        store.pulls.insert(
            filter,
            ItemPages {
                items,
                total,
                has_more: false,
            },
        );
    }
    let issues = issues();
    store.issues = ItemPages {
        total: issues.len() as i64,
        items: issues,
        has_more: false,
    };
    store.repos = repos();
    store.runs = runs();
    store.inbox.items = notifications();
    store.inbox.loaded = true;
    store.last_updated = Some(Utc::now());
    store.projects = vec![Project {
        id: "project-1".into(),
        number: 1,
        title: "Rocket 3.0".into(),
        summary: "Everything for the next major release".into(),
        owner: "octocat".into(),
        url: "https://github.com/octocat".into(),
        closed: false,
        item_count: 6,
        updated_at: hours(3),
    }];
    let all = store.loaded_items();
    for item in &all {
        store
            .details
            .insert(item.id.clone(), Load::ready(detail(item)));
    }
    // Every commit of the sample history shows the same change.
    let repositories: Vec<Repo> = store.repos.clone();
    for repo in &repositories {
        let name = &repo.full_name;
        let branch = repo.default_branch.clone().unwrap_or_else(|| "HEAD".into());
        store
            .commits
            .insert(format!("repo:{name}:{branch}"), Load::ready(history_of()));
        for commit in history_of() {
            for sha in [commit.sha.clone(), commit.sha.chars().take(7).collect()] {
                let detail = CommitDetail {
                    commit: commit.clone(),
                    message: format!("{}\n\nWaits longer after each failure.", commit.headline),
                    additions: 11,
                    deletions: 3,
                    files: vec![ChangedFile {
                        filename: "src/upload.rs".into(),
                        status: "modified".into(),
                        additions: 11,
                        deletions: 3,
                        patch: Some(PATCH.into()),
                        previous_filename: None,
                    }],
                };
                store
                    .commit
                    .insert(format!("{name}:{sha}"), Load::ready(detail));
            }
        }
    }
    for item in all.iter().filter(|i| i.kind == ItemKind::PullRequest) {
        store
            .commits
            .insert(format!("pr:{}", item.id), Load::ready(history_of()));
    }
    let cards: Vec<WorkItem> = all.iter().take(6).cloned().collect();
    store
        .boards
        .insert("project-1".into(), Load::ready(board("project-1", &cards)));
    store.project_info.insert(
        "project-1".into(),
        Load::ready(ProjectInfo {
            readme: "## Goals\nShip resumable uploads and the new dashboard.".into(),
            public: Some(true),
            created_at: hours(900),
            creator: Some("octocat".into()),
            repositories: vec![REPOS[0].into()],
        }),
    );
    for repo in store.repos.clone() {
        let name = repo.full_name.clone();
        for path in ["", "src", "docs"] {
            let location = CodeLocation::root(repo.clone()).child(path, true);
            store
                .listings
                .insert(location.key(), Load::ready(listing(path)));
        }
        let root = CodeLocation::root(repo.clone());
        for (path, text) in [
            ("README.md", "# Rocket\n\nUpload anything, anywhere."),
            ("Cargo.toml", "[package]\nname = \"rocket\"\nversion = \"2.3.0\""),
            ("src/upload.rs", "use std::time::Duration;\n\n/// Sends a file, trying again when the network drops.\npub fn upload(path: &str, attempts: u32) -> Result<(), Error> {\n    send(path)\n}"),
            ("docs/uploads.md", "# Uploads\n\nA failed upload is tried again."),
        ] {
            let file = CodeFile { size: text.len() as i64, text: Some(text.into()), ..CodeFile::default() };
            store.files.insert(root.child(path, false).key(), Load::ready(file));
        }
        let data = store.repo.entry(name.clone()).or_default();
        let of = |items: &[WorkItem], kind| {
            let items: Vec<WorkItem> = items
                .iter()
                .filter(|i| i.repo == name && i.kind == kind)
                .cloned()
                .collect();
            ItemPages {
                total: items.len() as i64,
                items,
                has_more: false,
            }
        };
        data.items = Load::ready((of(&all, ItemKind::PullRequest), of(&all, ItemKind::Issue)));
        data.releases = Load::ready(releases(&name));
        data.branches = Load::ready(vec![
            Branch {
                name: "main".into(),
                updated: hours(8),
            },
            Branch {
                name: "feature/retry-backoff".into(),
                updated: hours(2),
            },
        ]);
        data.workflows = Load::ready(vec![
            Workflow {
                id: 1,
                name: "CI".into(),
                path: ".github/workflows/ci.yml".into(),
                state: "active".into(),
            },
            Workflow {
                id: 2,
                name: "Release".into(),
                path: ".github/workflows/release.yml".into(),
                state: "active".into(),
            },
        ]);
        data.runs = Load::ready(
            store
                .runs
                .iter()
                .filter(|r| r.repo() == name)
                .cloned()
                .collect(),
        );
    }
    for run in store.runs.clone() {
        store.run_data.insert(run.id, run_data(&run));
    }
}

/// Merged and closed pull requests, and one repository's.
pub fn history(key: &HistoryKey) -> ItemPages {
    let items: Vec<WorkItem> = match (&key.scope, key.state) {
        (Scope::RepoIssues(repo), PrState::Open) => {
            issues().into_iter().filter(|i| &i.repo == repo).collect()
        }
        (Scope::Repo(repo), PrState::Open) => pulls()
            .pop()
            .map(|p| p.1)
            .unwrap_or_default()
            .into_iter()
            .filter(|i| &i.repo == repo)
            .collect(),
        (scope, state) => {
            let kind = if matches!(scope, Scope::RepoIssues(_)) {
                ItemKind::Issue
            } else {
                ItemKind::PullRequest
            };
            let repo = match scope {
                Scope::Repo(r) | Scope::RepoIssues(r) => r.as_str(),
                Scope::Filter(_) => REPOS[0],
            };
            let mut old = item(
                101,
                kind,
                repo,
                "Show progress while uploading",
                "octocat",
                200,
            );
            old.state = if state == PrState::Closed {
                ItemState::Closed
            } else {
                ItemState::Merged
            };
            vec![old]
        }
    };
    ItemPages {
        total: items.len() as i64,
        items,
        has_more: false,
    }
}

/// What can be picked in the reviewers, assignees and labels dialogs.
pub fn choices(list: ManagedList) -> Vec<Choice> {
    let names: &[(&str, Option<&str>)] = match list {
        ManagedList::Labels => &[
            ("bug", Some("d73a4a")),
            ("enhancement", Some("a2eeef")),
            ("performance", Some("fbca04")),
        ],
        _ => &[("hubot", None), ("mona", None), ("defunkt", None)],
    };
    names
        .iter()
        .map(|(n, c)| Choice {
            id: (*n).into(),
            title: (*n).into(),
            color: c.map(Into::into),
        })
        .collect()
}

/// What comparing two branches finds.
pub fn comparison() -> Comparison {
    Comparison {
        ahead: 2,
        behind: 0,
        files: 2,
        commits: vec![
            "Retry uploads with exponential backoff".into(),
            "Document the retries".into(),
        ],
        sole_message: None,
    }
}

/// A workflow that can be run by hand.
pub const WORKFLOW: &str = "on:
  workflow_dispatch:
    inputs:
      version:
        description: Version to release
        required: true
        default: v2.3.0
      prerelease:
        type: boolean
        default: false
";

/// Sample answers for the pages that read GitHub's JSON as it comes, by the key they are kept under.
pub fn data(key: &str) -> serde_json::Value {
    use serde_json::json;
    let now = chrono::Utc::now();
    let ago = |hours: i64| (now - chrono::Duration::hours(hours)).to_rfc3339();
    let who = |login: &str| json!({ "login": login });
    let repo = json!({ "nameWithOwner": "acme/rocket" });
    let linked = |id: &str, number: i64, title: &str, state: &str| json!({ "id": id, "number": number, "title": title, "state": state, "repository": repo });
    let kind = key.split(':').next().unwrap_or_default();
    match kind {
        "issue" => json!({
            "node": {
                "issueType": { "id": "T1", "name": "Bug" },
                "parent": linked("P", 90, "Reliability for the 3.0 launch", "OPEN"),
                "subIssues": { "nodes": [
                    linked("S1", 144, "Reproduce on a slow network", "CLOSED"),
                    linked("S2", 145, "Add a retry with backoff", "OPEN"),
                ] },
                "blockedBy": { "nodes": [linked("B1", 131, "Upgrade the upload library", "OPEN")] },
                "blocking": { "nodes": [] },
                "issueFieldValues": { "nodes": [
                    { "value": "High", "field": { "id": "F1" } },
                ] },
            },
            "repository": {
                "issueTypes": { "nodes": [
                    { "id": "T1", "name": "Bug", "isEnabled": true },
                    { "id": "T2", "name": "Feature", "isEnabled": true },
                ] },
                "issueFields": { "nodes": [
                    { "__typename": "IssueFieldSingleSelect", "id": "F1", "name": "Priority",
                      "options": [{ "id": "O1", "name": "High" }, { "id": "O2", "name": "Low" }] },
                    { "__typename": "IssueFieldDate", "id": "F2", "name": "Target date" },
                ] },
            },
        }),
        "milestones" => json!([{ "number": 3, "title": "3.0" }, { "number": 4, "title": "3.1" }]),
        "projfields" => json!({ "node": { "fields": { "nodes": [
            { "id": "f1", "name": "Priority", "dataType": "SINGLE_SELECT",
              "options": [{ "id": "p1", "name": "P0" }, { "id": "p2", "name": "P1" }] },
            { "id": "f2", "name": "Estimate", "dataType": "NUMBER" },
            { "id": "f3", "name": "Due", "dataType": "DATE" },
        ] } } }),
        "merge" => json!({ "node": {
            "isInMergeQueue": false, "isMergeQueueEnabled": false, "mergeQueueEntry": null,
            "stack": { "number": 2, "size": 2, "entries": { "nodes": [
                { "position": 1, "pullRequest": { "id": "x", "number": 140, "title": "Split the uploader", "state": "OPEN" } },
                { "position": 2, "pullRequest": { "id": "y", "number": 142, "title": "Retry failed uploads", "state": "OPEN" } },
            ] } },
        } }),
        "branches" => json!([
            { "name": "main", "commit": { "sha": "4f2a9c1d0b" }, "protected": true },
            { "name": "feature/retry-backoff", "commit": { "sha": "9b7e2d4a11" }, "protected": false },
        ]),
        "tags" => json!([{ "name": "v2.2.0", "commit": { "sha": "1c0ffee5aa" } }]),
        "compare" => json!({
            "ahead_by": 1, "behind_by": 0,
            "commits": [{ "sha": "9b7e2d4a11", "commit": { "message": "Retry failed uploads", "author": { "name": "Lena", "date": ago(20) } } }],
            "files": [{ "filename": "src/upload.rs", "status": "modified", "additions": 2, "deletions": 1,
                "patch": "@@ -1,3 +1,4 @@\n fn upload() {\n-    send();\n+    retry(3, send);\n+    log();\n }" }],
        }),
        "repo" => json!({
            "description": "Upload anything, anywhere", "homepage": "", "default_branch": "main",
            "private": false, "archived": false, "permissions": { "admin": true },
            "has_issues": true, "has_projects": true, "has_wiki": false, "has_discussions": true,
            "allow_merge_commit": true, "allow_squash_merge": true, "allow_rebase_merge": false,
            "allow_auto_merge": true, "delete_branch_on_merge": false,
        }),
        "me" => json!({ "repository": {
            "viewerHasStarred": true, "viewerSubscription": "UNSUBSCRIBED", "viewerPermission": "ADMIN",
        } }),
        "blame" => json!({ "repository": { "object": { "blame": { "ranges": [
            { "startingLine": 1, "endingLine": 3, "commit": { "oid": "4f2a9c1", "messageHeadline": "Set up the project",
              "committedDate": ago(900), "author": { "name": "Sam", "user": { "login": "samir" } } } },
            { "startingLine": 4, "endingLine": 400, "commit": { "oid": "9b7e2d4", "messageHeadline": "Retry failed uploads",
              "committedDate": ago(20), "author": { "name": "Lena", "user": { "login": "lena" } } } },
        ] } } } }),
        "search" => json!({ "items": [
            { "path": "src/upload.rs", "text_matches": [{ "fragment": "fn upload(file: &File) -> Result<()> {\n    retry(3, || send(file))\n}" }] },
            { "path": "README.md", "text_matches": [{ "fragment": "Uploads are retried three times." }] },
        ] }),
        "disc" => json!({ "repository": {
            "id": "R", "hasDiscussionsEnabled": true,
            "discussionCategories": { "nodes": [{ "id": "c1", "name": "Q&A" }, { "id": "c2", "name": "Ideas" }] },
            "discussions": { "nodes": [
                { "id": "D1", "title": "How do I sign the macOS build?", "number": 12, "updatedAt": ago(3),
                  "isAnswered": true, "upvoteCount": 4, "author": who("mika"), "category": { "name": "Q&A" },
                  "comments": { "totalCount": 2 } },
                { "id": "D2", "title": "Dark mode for the dashboard", "number": 9, "updatedAt": ago(50),
                  "isAnswered": false, "upvoteCount": 11, "author": who("lena"), "category": { "name": "Ideas" },
                  "comments": { "totalCount": 5 } },
            ] },
        } }),
        "discussion" => json!({ "node": {
            "id": "D1", "title": "How do I sign the macOS build?", "url": "https://github.com/acme/rocket/discussions/12",
            "body": "The build works but macOS says it is from an **unidentified developer**.", "createdAt": ago(30),
            "upvoteCount": 4, "viewerHasUpvoted": false, "viewerCanUpvote": true, "author": who("mika"),
            "comments": { "totalCount": 1, "nodes": [
                { "id": "DC1", "body": "Run `codesign` with your Developer ID, then notarize it.", "createdAt": ago(20),
                  "isAnswer": true, "viewerCanMarkAsAnswer": false, "viewerCanUnmarkAsAnswer": true, "author": who("samir"),
                  "replies": { "nodes": [{ "id": "R1", "body": "That worked, thank you.", "createdAt": ago(3), "author": who("mika") }] } },
            ] },
        } }),
        "sec" if key.starts_with("sec:dependabot") => json!([
            { "number": 7, "html_url": "https://github.com", "dependency": { "package": { "name": "openssl" }, "manifest_path": "Cargo.lock" },
              "security_advisory": { "summary": "Use-after-free in certificate parsing", "severity": "high" } },
        ]),
        "sec" if key.starts_with("sec:code") => json!([
            { "number": 2, "html_url": "https://github.com", "rule": { "description": "Uncontrolled data used in a path", "severity": "warning" },
              "most_recent_instance": { "location": { "path": "src/files.rs", "start_line": 42 } } },
        ]),
        "sec" => json!([]),
        "pending" => json!([
            { "environment": { "id": 1, "name": "production" }, "current_user_can_approve": true },
        ]),
        "secrets" => json!({ "secrets": [{ "name": "SIGNING_KEY", "updated_at": ago(400) }] }),
        "variables" => json!({ "variables": [{ "name": "DEPLOY_REGION", "value": "eu-west-1" }] }),
        "caches" => json!({ "actions_caches": [
            { "id": 5, "key": "cargo-macos-4f2a", "ref": "refs/heads/main", "size_in_bytes": 412000000, "last_accessed_at": ago(5) },
        ] }),
        _ => json!(null),
    }
}
