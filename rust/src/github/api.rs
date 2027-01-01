//! Lists, pull requests, notifications, code, releases, Actions, projects and search.

use super::parse::*;
use super::{api_error, validate, Client, Error, Request, Result};
use crate::model::*;
use crate::queries;
use serde_json::{json, Map, Value};
use std::collections::HashMap;

#[derive(Clone, Debug, Default)]
pub struct ActivityPoll {
    pub modified: bool,
    pub last_modified: Option<String>,
    pub newest: Option<Date>,
    pub interval: u64,
}

#[derive(Clone, Debug, Default)]
pub struct SearchResults {
    pub repos: Vec<Repo>,
    pub items: Vec<WorkItem>,
}

pub const NOTIFICATION_PAGE: usize = 50;

fn repo_variables(full_name: &str) -> Result<Value> {
    if !is_repository_name(full_name) {
        return Err(api_error("Invalid repository name."));
    }
    let (owner, name) = full_name.split_once('/').unwrap_or_default();
    Ok(json!({ "owner": owner, "name": name }))
}

/// An issue or pull request from the REST API.
fn rest_item(v: &Value, kind: ItemKind, repo: &str) -> Result<WorkItem> {
    let id = v["node_id"]
        .as_str()
        .ok_or_else(|| api_error("Unexpected response from GitHub."))?;
    Ok(WorkItem {
        id: id.into(),
        kind,
        title: text(&v["title"]),
        number: int(&v["number"]),
        body: text(&v["body"]),
        url: text(&v["html_url"]),
        repo: repo.into(),
        author: author(&v["user"]),
        assignees: v["assignees"]
            .as_array()
            .into_iter()
            .flatten()
            .map(author)
            .collect(),
        state: if flag(&v["merged"]) {
            ItemState::Merged
        } else if v["state"] == "closed" {
            ItemState::Closed
        } else {
            ItemState::Open
        },
        is_draft: flag(&v["draft"]),
        updated_at: date(&v["updated_at"]),
        mergeable: "UNKNOWN".into(),
        merge_methods: MergeMethod::ALL.to_vec(),
        ..WorkItem::default()
    })
}

fn notification(v: &Value) -> Notification {
    Notification {
        id: text(&v["id"]),
        unread: flag(&v["unread"]),
        reason: text(&v["reason"]),
        updated_at: date(&v["updated_at"]),
        title: text(&v["subject"]["title"]),
        subject_type: text(&v["subject"]["type"]),
        subject_url: text(&v["subject"]["url"]),
        repo: text(&v["repository"]["full_name"]),
    }
}

impl Client {
    pub fn viewer(&self) -> Result<Viewer> {
        let v = self.graphql(queries::VIEWER, json!({}))?;
        let v = &v["viewer"];
        let login = v["login"]
            .as_str()
            .ok_or_else(|| api_error("Unexpected response from GitHub."))?;
        Ok(Viewer {
            login: login.into(),
            name: opt(&v["name"]),
        })
    }

    /// The first `pages` pages of a search.
    pub fn search(&self, query: &str, pages: usize) -> Result<ItemPages> {
        let mut result = ItemPages::default();
        let mut cursor: Option<String> = None;
        for _ in 0..pages.max(1) {
            let mut variables = json!({ "q": query });
            if let Some(cursor) = &cursor {
                variables["after"] = json!(cursor);
            }
            let data = self.graphql(queries::SEARCH, variables)?;
            result.append(items(&data["search"]));
            result.total = int(&data["search"]["totalCount"]);
            cursor = next(&data["search"]);
            if cursor.is_none() {
                break;
            }
        }
        result.has_more = cursor.is_some();
        Ok(result)
    }

    pub fn repositories(&self) -> Result<Vec<Repo>> {
        let mut result = Vec::new();
        let mut cursor: Option<String> = None;
        let mut login = String::new();
        // Capped at 500 repositories to keep refreshes quick.
        for _ in 0..10 {
            let variables = cursor
                .as_ref()
                .map_or(json!({}), |c| json!({ "cursor": c }));
            let data = self.graphql(queries::REPOSITORIES, variables)?;
            login = text(&data["viewer"]["login"]);
            let page = &data["viewer"]["repositories"];
            result.extend(nodes(page).filter_map(repo));
            cursor = next(page);
            if cursor.is_none() {
                break;
            }
        }
        self.supplement(&login, &mut result);
        Ok(result)
    }

    /// Fetch a page for every repository, so busy projects cannot crowd out smaller ones.
    pub fn repository_issues(
        &self,
        repos: &[Repo],
        pages: usize,
    ) -> Result<(ItemPages, HashMap<String, i64>)> {
        let fields = format!("issues(first:50, after:$cursor, states:OPEN, orderBy:{{field:UPDATED_AT,direction:DESC}}) {{
            totalCount pageInfo {{ hasNextPage endCursor }} nodes {{ {} }} }}", queries::ISSUE_FIELDS);
        let batch = format!("query($ids:[ID!]!, $cursor:String) {{ nodes(ids:$ids) {{ ... on Repository {{ nameWithOwner {fields} }} }} }}");
        let older = format!("query($owner:String!, $name:String!, $cursor:String) {{ repository(owner:$owner,name:$name) {{ {fields} }} }}");
        let mut result = ItemPages::default();
        let mut counts = HashMap::new();
        for cli in [false, true] {
            let group: Vec<_> = repos.iter().filter(|r| r.via_cli == cli).collect();
            for chunk in group.chunks(50) {
                let ids: Vec<_> = chunk.iter().map(|r| &r.id).collect();
                let vars = json!({"ids":ids});
                let data = if cli {
                    match self.cli_issue_batch(chunk, &batch, &vars) {
                        Ok(data) => data,
                        // Missing counts trigger the partial-results warning in the Issues tab.
                        Err(_) if !counts.is_empty() => continue,
                        Err(error) => return Err(error),
                    }
                } else {
                    self.graphql(&batch, vars)?
                };
                let nodes = data["nodes"]
                    .as_array()
                    .ok_or_else(|| api_error("GitHub did not return the repository list."))?;
                for node in nodes {
                    let Some(name) = node["nameWithOwner"].as_str() else {
                        continue;
                    };
                    let page = &node["issues"];
                    let Some(total) = page["totalCount"].as_i64() else {
                        continue;
                    };
                    counts.insert(name.to_string(), total);
                    result.total += total;
                    result.items.extend(items(page));
                    let mut cursor = next(page);
                    for _ in 1..pages {
                        let Some(after) = cursor.take() else {
                            break;
                        };
                        let mut vars = repo_variables(name)?;
                        vars["cursor"] = json!(after);
                        let found = self.graphql(&older, vars)?;
                        let page = &found["repository"]["issues"];
                        result.append(items(page));
                        cursor = next(page);
                    }
                    result.has_more |= cursor.is_some();
                }
            }
        }
        result
            .items
            .sort_by_key(|i| std::cmp::Reverse(i.updated_at));
        Ok((result, counts))
    }

    /// A repository's open pull requests and issues, as many pages of 50 of each as asked for.
    pub fn repo_items(
        &self,
        full_name: &str,
        pr_pages: usize,
        issue_pages: usize,
    ) -> Result<(ItemPages, ItemPages)> {
        let (mut prs, mut issues) = (ItemPages::default(), ItemPages::default());
        let (mut pr_cursor, mut issue_cursor): (Option<String>, Option<String>) = (None, None);
        for index in 0..pr_pages.max(issue_pages).max(1) {
            let wants_prs = index == 0 || (index < pr_pages && pr_cursor.is_some());
            let wants_issues = index == 0 || (index < issue_pages && issue_cursor.is_some());
            if !wants_prs && !wants_issues {
                break;
            }
            let mut variables = repo_variables(full_name)?;
            if let Some(c) = &pr_cursor {
                variables["prs"] = json!(c);
            }
            if let Some(c) = &issue_cursor {
                variables["issues"] = json!(c);
            }
            let data = self.graphql(queries::REPO_ITEMS, variables)?;
            let found = &data["repository"];
            // The list that isn't being read further comes along anyway, and is ignored.
            if wants_prs {
                prs.append(items(&found["pullRequests"]));
                prs.total = int(&found["pullRequests"]["totalCount"]);
                pr_cursor = next(&found["pullRequests"]);
            }
            if wants_issues {
                issues.append(items(&found["issues"]));
                issues.total = int(&found["issues"]["totalCount"]);
                issue_cursor = next(&found["issues"]);
            }
        }
        prs.has_more = pr_cursor.is_some();
        issues.has_more = issue_cursor.is_some();
        Ok((prs, issues))
    }

    // Projects

    pub fn projects(&self) -> Result<Vec<Project>> {
        let data = self.graphql(queries::USER_PROJECTS, json!({}))?;
        let mut all: Vec<Project> = nodes(&data["viewer"]["projectsV2"])
            .filter_map(project)
            .collect();
        // Organisation access can be restricted (SSO, missing read:org); personal projects still show.
        match self.graphql(queries::ORG_PROJECTS, json!({})) {
            Ok(data) => all.extend(
                nodes(&data["viewer"]["organizations"])
                    .flat_map(|o| nodes(&o["projectsV2"]).filter_map(project)),
            ),
            Err(Error::RateLimited(limit)) => return Err(Error::RateLimited(limit)),
            Err(_) => {}
        }
        all.sort_by_key(|p| std::cmp::Reverse(p.updated_at));
        Ok(all)
    }

    pub fn board(&self, project_id: &str) -> Result<ProjectBoard> {
        let mut board = ProjectBoard {
            project_id: project_id.into(),
            ..ProjectBoard::default()
        };
        let mut cursor: Option<String> = None;
        for _ in 0..10 {
            let mut variables = json!({ "id": project_id });
            if let Some(c) = &cursor {
                variables["cursor"] = json!(c);
            }
            let data = self.graphql(queries::BOARD, variables)?;
            let node = &data["node"];
            board.status_field = opt(&node["field"]["id"]);
            board.columns = node["field"]["options"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|o| StatusOption {
                    id: text(&o["id"]),
                    name: text(&o["name"]),
                    color: text(&o["color"]),
                })
                .collect();
            board.cards.extend(nodes(&node["items"]).filter_map(|c| {
                Some(ProjectCard {
                    id: text(&c["id"]),
                    status: opt(&c["fieldValueByName"]["optionId"]),
                    item: item(&c["content"])?,
                })
            }));
            cursor = next(&node["items"]);
            if cursor.is_none() {
                break;
            }
        }
        Ok(board)
    }

    pub fn move_card(
        &self,
        card: &str,
        project: &str,
        field: &str,
        option: Option<&str>,
    ) -> Result<()> {
        let mut variables = json!({ "project": project, "item": card, "field": field });
        let query = match option {
            Some(option) => {
                variables["option"] = json!(option);
                queries::MOVE_CARD
            }
            None => queries::CLEAR_CARD_STATUS,
        };
        self.graphql(query, variables).map(drop)
    }

    pub fn project_info(&self, project_id: &str) -> Result<ProjectInfo> {
        let data = self.graphql(queries::PROJECT_INFO, json!({ "id": project_id }))?;
        let node = &data["node"];
        Ok(ProjectInfo {
            readme: text(&node["readme"]),
            public: node["public"].as_bool(),
            created_at: date(&node["createdAt"]),
            creator: opt(&node["creator"]["login"]),
            repositories: nodes(&node["repositories"])
                .map(|r| text(&r["nameWithOwner"]))
                .collect(),
        })
    }

    // Writing on pull requests and issues

    pub fn post_comment(&self, item: &WorkItem, body: &str) -> Result<()> {
        let path = format!("/repos/{}/issues/{}/comments", item.repo, item.number);
        self.send(Request::new("POST", path).body(json!({ "body": body })))
            .map(drop)
    }

    /// Invites someone to a repository, or changes what they may do there.
    pub fn add_collaborator(&self, repo: &str, login: &str, permission: &str) -> Result<()> {
        let request = Request::new("PUT", format!("/repos/{repo}/collaborators/{login}"))
            .body(json!({ "permission": permission }));
        // GitHub answers "Not Found" both for an unknown name and for not being an admin.
        self.send(request).map(drop).map_err(|error| match error {
            Error::Api(message) if message == "Not Found" => api_error(format!(
                "GitHub has no user named {login}, or you are not an admin of {repo}."
            )),
            other => other,
        })
    }

    pub fn merge_message(&self, item: &WorkItem, method: MergeMethod) -> Result<(String, String)> {
        let data = self.graphql(
            queries::MERGE_MESSAGE,
            json!({ "id": item.id, "method": method.raw().to_uppercase() }),
        )?;
        Ok((
            text(&data["node"]["viewerMergeHeadlineText"]),
            text(&data["node"]["viewerMergeBodyText"]),
        ))
    }

    pub fn merge(
        &self,
        item: &WorkItem,
        method: MergeMethod,
        message: Option<&(String, String)>,
    ) -> Result<()> {
        let mut payload = json!({ "merge_method": method.raw() });
        if let Some((headline, body)) = message {
            if !headline.is_empty() {
                payload["commit_title"] = json!(headline);
            }
            payload["commit_message"] = json!(body);
        }
        // GitHub rejects the merge if new commits arrived since this PR was displayed.
        if let Some(sha) = &item.head_sha {
            payload["sha"] = json!(sha);
        }
        let path = format!("/repos/{}/pulls/{}", item.repo, item.number);
        if self.get(path.clone())?["stack"].is_null() {
            return self
                .send(Request::new("PUT", format!("{path}/merge")).body(payload))
                .map(drop);
        }
        // GitHub merges a stack in the background, so ask until it says how that went.
        let path = format!("{path}/merge-async");
        let mut answer = self.json(Request::new("PUT", path.clone()).body(payload))?;
        let uuid = text(&answer["details"]["uuid"]);
        for _ in 0..30 {
            match answer["status"].as_str() {
                Some("merged" | "enqueued") => return Ok(()),
                Some("pending") => std::thread::sleep(std::time::Duration::from_secs(2)),
                _ => {
                    let why = answer["details"]["message"].as_str();
                    return Err(api_error(
                        why.unwrap_or("GitHub could not merge the stack."),
                    ));
                }
            }
            answer = self.get(format!("{path}/{uuid}"))?;
        }
        Err(api_error(
            "GitHub is still merging the stack. Refresh in a moment.",
        ))
    }

    pub fn set_state(&self, item: &WorkItem, open: bool) -> Result<()> {
        let path = format!("/repos/{}/issues/{}", item.repo, item.number);
        let state = if open { "open" } else { "closed" };
        self.send(Request::new("PATCH", path).body(json!({ "state": state })))
            .map(drop)
    }

    // Reviewing lines

    fn comment_payload(range: &LineRange, body: &str) -> Value {
        let mut payload = json!({ "path": range.path, "body": body, "line": range.line, "side": range.side.raw() });
        if let Some(start) = range.start_line {
            payload["start_line"] = json!(start);
            payload["start_side"] = json!(range.start_side.unwrap_or(range.side).raw());
        }
        payload
    }

    pub fn post_line_comment(&self, item: &WorkItem, range: &LineRange, body: &str) -> Result<()> {
        let commit = item
            .head_sha
            .as_ref()
            .ok_or_else(|| api_error("This pull request's latest commit is unknown."))?;
        let mut payload = Self::comment_payload(range, body);
        payload["commit_id"] = json!(commit);
        let path = format!("/repos/{}/pulls/{}/comments", item.repo, item.number);
        self.send(Request::new("POST", path).body(payload))
            .map(drop)
    }

    pub fn submit_review(
        &self,
        item: &WorkItem,
        verdict: Verdict,
        body: &str,
        comments: &[DraftComment],
        commit: Option<&str>,
    ) -> Result<()> {
        let mut payload = json!({ "event": verdict.raw() });
        if !body.is_empty() {
            payload["body"] = json!(body);
        }
        if let Some(sha) = commit.or(item.head_sha.as_deref()) {
            payload["commit_id"] = json!(sha);
        }
        if !comments.is_empty() {
            payload["comments"] = comments
                .iter()
                .map(|c| Self::comment_payload(&c.range, &c.body))
                .collect();
        }
        let path = format!("/repos/{}/pulls/{}/reviews", item.repo, item.number);
        self.send(Request::new("POST", path).body(payload))
            .map(drop)
    }

    pub fn reply(&self, thread: &str, body: &str) -> Result<()> {
        self.graphql(
            queries::REPLY_TO_THREAD,
            json!({ "thread": thread, "body": body }),
        )
        .map(drop)
    }

    pub fn set_resolved(&self, resolved: bool, thread: &str) -> Result<()> {
        let query = if resolved {
            queries::RESOLVE_THREAD
        } else {
            queries::UNRESOLVE_THREAD
        };
        self.graphql(query, json!({ "thread": thread })).map(drop)
    }

    // Managing a pull request

    pub fn choices(&self, list: ManagedList, item: &WorkItem, search: &str) -> Result<Vec<Choice>> {
        let mut variables = repo_variables(&item.repo)?;
        if !search.is_empty() {
            variables["search"] = json!(search);
        }
        if list == ManagedList::Labels {
            let data = self.graphql(queries::REPO_LABELS, variables)?;
            return Ok(nodes(&data["repository"]["labels"])
                .map(|l| Choice {
                    id: text(&l["name"]),
                    title: text(&l["name"]),
                    color: opt(&l["color"]),
                })
                .collect());
        }
        let data = self.graphql(queries::ASSIGNABLE_USERS, variables)?;
        let users = nodes(&data["repository"]["assignableUsers"]).map(|u| Choice {
            id: author(u),
            title: author(u),
            color: None,
        });
        if list != ManagedList::Reviewers {
            return Ok(users.collect());
        }
        // Only organisation repositories have teams.
        let teams = self
            .get(format!("/repos/{}/teams?per_page=100", item.repo))
            .unwrap_or_default();
        let search = search.to_lowercase();
        Ok(teams
            .as_array()
            .into_iter()
            .flatten()
            .map(|t| Choice {
                id: format!("{TEAM_PREFIX}{}", text(&t["slug"])),
                title: text(&t["name"]),
                color: None,
            })
            .filter(|t| t.title.to_lowercase().contains(&search))
            .chain(users.filter(|u| u.id != item.author))
            .collect())
    }

    pub fn change_list(
        &self,
        list: ManagedList,
        item: &WorkItem,
        added: &[String],
        removed: &[String],
    ) -> Result<()> {
        let issue = format!("/repos/{}/issues/{}", item.repo, item.number);
        match list {
            ManagedList::Reviewers => {
                let payload = |ids: &[String]| {
                    let teams: Vec<&str> = ids
                        .iter()
                        .filter_map(|i| i.strip_prefix(TEAM_PREFIX))
                        .collect();
                    let people: Vec<&String> =
                        ids.iter().filter(|i| !i.starts_with(TEAM_PREFIX)).collect();
                    json!({ "reviewers": people, "team_reviewers": teams })
                };
                let path = format!(
                    "/repos/{}/pulls/{}/requested_reviewers",
                    item.repo, item.number
                );
                if !removed.is_empty() {
                    self.send(Request::new("DELETE", &path).body(payload(removed)))?;
                }
                if !added.is_empty() {
                    self.send(Request::new("POST", &path).body(payload(added)))?;
                }
            }
            ManagedList::Assignees => {
                let path = format!("{issue}/assignees");
                // Removing first makes room when the list is full.
                if !removed.is_empty() {
                    self.send(Request::new("DELETE", &path).body(json!({ "assignees": removed })))?;
                }
                if !added.is_empty() {
                    let answer =
                        self.json(Request::new("POST", &path).body(json!({ "assignees": added })))?;
                    // GitHub reports success even for people it leaves out.
                    let assigned: Vec<String> = answer["assignees"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .map(|a| text(&a["login"]).to_lowercase())
                        .collect();
                    let ignored: Vec<&str> = added
                        .iter()
                        .filter(|a| !assigned.contains(&a.to_lowercase()))
                        .map(String::as_str)
                        .collect();
                    if !ignored.is_empty() {
                        return Err(api_error(format!(
                            "GitHub didn't assign {}.",
                            ignored.join(", ")
                        )));
                    }
                }
            }
            ManagedList::Labels => {
                if !added.is_empty() {
                    self.send(
                        Request::new("POST", format!("{issue}/labels"))
                            .body(json!({ "labels": added })),
                    )?;
                }
                for name in removed {
                    self.send(Request::new(
                        "DELETE",
                        format!("{issue}/labels/{}", escape(name, "")),
                    ))?;
                }
            }
        }
        Ok(())
    }

    pub fn set_title(&self, item: &WorkItem, title: &str) -> Result<()> {
        let path = format!("/repos/{}/pulls/{}", item.repo, item.number);
        self.send(Request::new("PATCH", path).body(json!({ "title": title })))
            .map(drop)
    }

    pub fn mark_ready(&self, item: &WorkItem) -> Result<()> {
        self.graphql(queries::MARK_READY, json!({ "id": item.id }))
            .map(drop)
    }

    pub fn convert_to_draft(&self, item: &WorkItem) -> Result<()> {
        self.graphql(queries::CONVERT_TO_DRAFT, json!({ "id": item.id }))
            .map(drop)
    }

    pub fn update_branch(&self, item: &WorkItem) -> Result<()> {
        let mut variables = json!({ "id": item.id });
        if let Some(sha) = &item.head_sha {
            variables["head"] = json!(sha);
        }
        self.graphql(queries::UPDATE_BRANCH, variables).map(drop)
    }

    pub fn enable_auto_merge(
        &self,
        item: &WorkItem,
        method: MergeMethod,
        message: Option<&(String, String)>,
    ) -> Result<()> {
        let mut variables = json!({ "id": item.id, "method": method.raw().to_uppercase() });
        if let Some(sha) = &item.head_sha {
            variables["head"] = json!(sha);
        }
        if let Some((headline, body)) = message {
            if !headline.is_empty() {
                variables["headline"] = json!(headline);
            }
            variables["body"] = json!(body);
        }
        self.graphql(queries::ENABLE_AUTO_MERGE, variables)
            .map(drop)
    }

    pub fn disable_auto_merge(&self, item: &WorkItem) -> Result<()> {
        self.graphql(queries::DISABLE_AUTO_MERGE, json!({ "id": item.id }))
            .map(drop)
    }

    // New pull requests

    pub fn branches(&self, repo: &str) -> Result<Vec<Branch>> {
        let mut result = Vec::new();
        let mut cursor: Option<String> = None;
        for _ in 0..5 {
            let mut variables = repo_variables(repo)?;
            if let Some(c) = &cursor {
                variables["cursor"] = json!(c);
            }
            let data = self.graphql(queries::BRANCHES, variables)?;
            let refs = &data["repository"]["refs"];
            result.extend(nodes(refs).map(|r| Branch {
                name: text(&r["name"]),
                updated: date(&r["target"]["committedDate"]),
            }));
            cursor = next(refs);
            if cursor.is_none() {
                break;
            }
        }
        result.sort_by_key(|b| std::cmp::Reverse(b.updated));
        Ok(result)
    }

    pub fn compare(&self, base: &str, head: &str, repo: &str) -> Result<Comparison> {
        let path = format!(
            "/repos/{repo}/compare/{}...{}?per_page=100",
            escape(base, "/"),
            escape(head, "/")
        );
        let v = self.get(path)?;
        let messages: Vec<String> = v["commits"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|c| text(&c["commit"]["message"]))
            .collect();
        let ahead = int(&v["ahead_by"]);
        Ok(Comparison {
            ahead,
            behind: int(&v["behind_by"]),
            files: v["files"].as_array().map_or(0, Vec::len),
            commits: messages
                .iter()
                .map(|m| m.lines().next().unwrap_or("").into())
                .collect(),
            sole_message: (ahead == 1).then(|| messages.first().cloned()).flatten(),
        })
    }

    pub fn create_pull_request(
        &self,
        repo: &str,
        title: &str,
        head: &str,
        base: &str,
        body: &str,
        draft: bool,
    ) -> Result<WorkItem> {
        let payload =
            json!({ "title": title, "head": head, "base": base, "body": body, "draft": draft });
        let v = self.json(Request::new("POST", format!("/repos/{repo}/pulls")).body(payload))?;
        let mut item = rest_item(&v, ItemKind::PullRequest, repo)?;
        item.head_branch = Some(head.into());
        item.base_branch = Some(base.into());
        Ok(item)
    }

    // Notifications

    /// A request whose refusal means the token can't read notifications.
    fn notification_request(&self, request: Request) -> Result<Vec<u8>> {
        let reading = request.method == "GET";
        let (status, _, body) = self.send_raw(request)?;
        if status == 403 || (status == 404 && reading) {
            let reason = serde_json::from_slice::<Value>(&body)
                .ok()
                .and_then(|v| opt(&v["message"]))
                .unwrap_or_else(|| format!("Error {status}"));
            return Err(api_error(format!(
                "GitHub refused access to notifications ({reason}). Use a classic token with the repo or \
                 notifications scope; fine-grained tokens can't read notifications."
            )));
        }
        validate(status, &body)?;
        Ok(body)
    }

    pub fn notifications(&self, all: bool, max_pages: usize) -> Result<(Vec<Notification>, bool)> {
        let mut result = Vec::new();
        for page in 1..=max_pages.max(1) {
            let path = format!("/notifications?all={all}&per_page={NOTIFICATION_PAGE}&page={page}");
            let body = self.notification_request(Request::new("GET", path))?;
            let batch: Vec<Value> = serde_json::from_slice(&body)
                .map_err(|_| api_error("Unexpected response from GitHub."))?;
            result.extend(batch.iter().map(notification));
            if batch.len() < NOTIFICATION_PAGE {
                return Ok((result, false));
            }
        }
        Ok((result, true))
    }

    fn thread_path(id: &str) -> Result<String> {
        if id.is_empty() || !id.bytes().all(|b| b.is_ascii_digit()) {
            return Err(api_error("Unknown notification."));
        }
        Ok(format!("/notifications/threads/{id}"))
    }

    pub fn mark_read(&self, id: &str) -> Result<()> {
        self.notification_request(Request::new("PATCH", Self::thread_path(id)?))
            .map(drop)
    }

    pub fn mute_thread(&self, id: &str) -> Result<()> {
        self.notification_request(
            Request::new("PUT", format!("{}/subscription", Self::thread_path(id)?))
                .body(json!({"ignored":true})),
        )
        .map(drop)
    }
    pub fn mark_done(&self, id: &str) -> Result<()> {
        self.notification_request(Request::new("DELETE", Self::thread_path(id)?))
            .map(drop)
    }

    pub fn mark_all_read(&self, up_to: Date) -> Result<()> {
        let body = json!({ "last_read_at": up_to.to_rfc3339(), "read": true });
        self.notification_request(Request::new("PUT", "/notifications").body(body))
            .map(drop)
    }

    pub fn item(&self, kind: ItemKind, number: i64, repo: &str) -> Result<WorkItem> {
        if !is_repository_name(repo) {
            return Err(api_error("Unknown repository."));
        }
        let collection = if kind == ItemKind::PullRequest {
            "pulls"
        } else {
            "issues"
        };
        let v = self.get(format!("/repos/{repo}/{collection}/{number}"))?;
        rest_item(&v, kind, repo)
    }

    /// Asks whether there is a new notification, at next to no cost while there isn't.
    pub fn poll_activity(&self, since: Option<&str>) -> Result<ActivityPoll> {
        let mut request = Request::new("GET", "/notifications?all=true&per_page=1");
        if let Some(since) = since {
            request = request.header("If-Modified-Since", since.to_string());
        }
        let (status, headers, body) = self.send_raw(request)?;
        let header = |name: &str| headers.get(name).and_then(|v| v.to_str().ok());
        let mut poll = ActivityPoll {
            modified: status != 304,
            last_modified: header("last-modified").map(str::to_string),
            newest: None,
            interval: header("x-poll-interval")
                .and_then(|v| v.parse().ok())
                .unwrap_or(60),
        };
        if poll.modified {
            validate(status, &body)?;
            let v: Value = serde_json::from_slice(&body)
                .map_err(|_| api_error("Unexpected response from GitHub."))?;
            poll.newest = date(&v[0]["updated_at"]);
        }
        Ok(poll)
    }

    // Code

    pub fn folder(&self, location: &CodeLocation) -> Result<Listing> {
        let mut variables = repo_variables(&location.repo.full_name)?;
        variables["ref"] = json!(location.qualified());
        variables["expression"] = json!(format!("{}:{}", location.qualified(), location.path));
        if !location.path.is_empty() {
            variables["path"] = json!(location.path);
        }
        let data = self.graphql(queries::FOLDER, variables)?;
        let repository = &data["repository"];
        let head = &repository["head"];
        let Some(oid) = head["oid"].as_str() else {
            // Only a repository without commits has no HEAD.
            let default = location.repo.default_branch.as_deref().unwrap_or("HEAD");
            if location.path.is_empty() && location.branch == default {
                return Ok(Listing::default());
            }
            return Err(api_error(format!(
                "The branch “{}” no longer exists.",
                location.branch
            )));
        };
        let Some(entries) = repository["tree"]["entries"].as_array() else {
            return Err(api_error(format!(
                "This folder doesn't exist on {}.",
                location.branch
            )));
        };
        let mut entries: Vec<CodeEntry> = entries
            .iter()
            .map(|e| {
                let name = text(&e["name"]);
                let kind = match e["type"].as_str() {
                    Some("tree") => EntryKind::Folder,
                    Some("commit") => EntryKind::Submodule,
                    _ if int(&e["mode"]) == 0o120000 => EntryKind::Symlink,
                    _ => EntryKind::File,
                };
                let path = opt(&e["path"]).unwrap_or_else(|| {
                    if location.path.is_empty() {
                        name.clone()
                    } else {
                        format!("{}/{name}", location.path)
                    }
                });
                CodeEntry { name, path, kind }
            })
            .collect();
        entries.sort_by_key(|e| {
            let folder = matches!(e.kind, EntryKind::Folder | EntryKind::Submodule);
            (!folder, e.name.to_lowercase())
        });
        let latest = nodes(&head["history"]).next().and_then(commit);
        let commit_count = int(&head["history"]["totalCount"]);
        Ok(Listing {
            entries,
            head: oid.into(),
            commit_count,
            latest,
            ..Listing::default()
        })
    }

    /// The last commit of several paths at once: one aliased history per path is the only way to ask.
    pub fn last_commits(
        &self,
        paths: &[String],
        repo: &str,
        head: &str,
    ) -> Result<HashMap<String, CommitSummary>> {
        if paths.is_empty() {
            return Ok(HashMap::new());
        }
        let histories: Vec<String> = paths
            .iter()
            .enumerate()
            .map(|(index, path)| {
                // A JSON string is also a valid GraphQL string.
                let literal = Value::from(path.as_str()).to_string();
                format!(
                    "p{index}: history(first: 1, path: {literal}) {{ nodes {{ {} }} }}",
                    queries::COMMIT_FIELDS
                )
            })
            .collect();
        let query = format!(
            "query($owner: String!, $name: String!, $oid: String!) {{ repository(owner: $owner, name: $name) {{ \
             object(expression: $oid) {{ ... on Commit {{ {} }} }} }} }}",
            histories.join("\n")
        );
        let mut variables = repo_variables(repo)?;
        variables["oid"] = json!(head);
        let data = self.graphql(&query, variables)?;
        let found = &data["repository"]["object"];
        Ok(paths
            .iter()
            .enumerate()
            .filter_map(|(i, path)| {
                let summary = nodes(&found[format!("p{i}")]).next().and_then(commit)?;
                Some((path.clone(), summary))
            })
            .collect())
    }

    pub fn file(&self, location: &CodeLocation) -> Result<CodeFile> {
        let mut variables = repo_variables(&location.repo.full_name)?;
        variables["expression"] = json!(format!("{}:{}", location.qualified(), location.path));
        let data = self.graphql(queries::FILE, variables)?;
        let blob = &data["repository"]["object"];
        let Some(size) = blob["byteSize"].as_i64() else {
            return Err(api_error(format!(
                "This file doesn't exist on {}.",
                location.branch
            )));
        };
        let mut file = CodeFile {
            size,
            binary: flag(&blob["isBinary"]),
            truncated: flag(&blob["isTruncated"]),
            text: opt(&blob["text"]),
            image: None,
        };
        if is_image(&location.path) && size <= LARGEST_IMAGE {
            let path = format!(
                "/repos/{}/contents/{}?ref={}",
                location.repo.full_name,
                escape(&location.path, "/"),
                escape(&location.qualified(), "/")
            );
            file.image = Some(std::sync::Arc::new(
                self.send(Request::new("GET", path).raw())?,
            ));
        }
        Ok(file)
    }

    // Releases

    pub fn releases(&self, repo: &str) -> Result<Vec<Release>> {
        self.decode(Request::new(
            "GET",
            format!("/repos/{repo}/releases?per_page=30"),
        ))
    }

    pub fn create_release(&self, release: &NewRelease, repo: &str) -> Result<Release> {
        let body = serde_json::to_value(release).map_err(|e| api_error(e.to_string()))?;
        self.decode(Request::new("POST", format!("/repos/{repo}/releases")).body(body))
    }

    pub fn publish_release(&self, id: i64, repo: &str) -> Result<Release> {
        self.decode(
            Request::new("PATCH", format!("/repos/{repo}/releases/{id}"))
                .body(json!({ "draft": false })),
        )
    }

    /// GitHub's generated name and description.
    pub fn release_notes(&self, repo: &str, tag: &str, target: &str) -> Result<(String, String)> {
        let body = json!({ "tag_name": tag, "target_commitish": target });
        let v = self.json(
            Request::new("POST", format!("/repos/{repo}/releases/generate-notes")).body(body),
        )?;
        Ok((text(&v["name"]), text(&v["body"])))
    }

    // Actions

    fn listed<T: serde::de::DeserializeOwned>(&self, path: String, key: &str) -> Result<Vec<T>> {
        let mut v = self.get(path)?;
        serde_json::from_value(v[key].take())
            .map_err(|_| api_error("Unexpected response from GitHub."))
    }

    pub fn builds(&self, repo: &str) -> Result<Vec<Run>> {
        self.listed(
            format!("/repos/{repo}/actions/runs?event=release&per_page=100"),
            "workflow_runs",
        )
    }
    pub fn runs(&self, repo: &str, limit: usize) -> Result<Vec<Run>> {
        self.listed(
            format!("/repos/{repo}/actions/runs?per_page={limit}"),
            "workflow_runs",
        )
    }

    pub fn run(&self, id: i64, repo: &str) -> Result<Run> {
        self.decode(Request::new(
            "GET",
            format!("/repos/{repo}/actions/runs/{id}"),
        ))
    }

    pub fn jobs(&self, run: i64, repo: &str) -> Result<Vec<Job>> {
        self.listed(
            format!("/repos/{repo}/actions/runs/{run}/jobs?per_page=100"),
            "jobs",
        )
    }

    pub fn workflows(&self, repo: &str) -> Result<Vec<Workflow>> {
        self.listed(
            format!("/repos/{repo}/actions/workflows?per_page=100"),
            "workflows",
        )
    }

    /// The end of a job's log.
    pub fn job_log(&self, job: i64, repo: &str) -> Result<JobLog> {
        // The redirect to the log's own host is followed without the token.
        let body = self.send(Request::new(
            "GET",
            format!("/repos/{repo}/actions/jobs/{job}/logs"),
        ))?;
        let text = String::from_utf8_lossy(&body);
        Ok(JobLog::new(&text))
    }

    pub fn artifacts(&self, run: i64, repo: &str) -> Result<Vec<Artifact>> {
        self.listed(
            format!("/repos/{repo}/actions/runs/{run}/artifacts?per_page=100"),
            "artifacts",
        )
    }

    pub fn download_artifact(
        &self,
        artifact: &Artifact,
        repo: &str,
        directory: &std::path::Path,
    ) -> Result<std::path::PathBuf> {
        let target = artifact.destination(directory);
        let partial = target.with_extension("zip.part");
        let fetched = self
            .download(
                &format!("/repos/{repo}/actions/artifacts/{}/zip", artifact.id),
                &partial,
            )
            .and_then(|()| {
                std::fs::rename(&partial, &target).map_err(|e| api_error(e.to_string()))
            });
        if fetched.is_err() {
            let _ = std::fs::remove_file(&partial);
        }
        fetched?;
        // As a browser would, so that macOS checks anything run from inside.
        let stamp = format!("0083;{:x};PRimeRust;", chrono::Utc::now().timestamp());
        let _ = std::process::Command::new("/usr/bin/xattr")
            .args(["-w", "com.apple.quarantine", &stamp])
            .arg(&target)
            .status();
        Ok(target)
    }

    pub fn workflow_source(&self, path: &str, repo: &str, branch: &str) -> Result<String> {
        let address = format!(
            "/repos/{repo}/contents/{}?ref={}",
            escape(path, "/"),
            escape(branch, "/")
        );
        let body = self.send(Request::new("GET", address).raw())?;
        Ok(String::from_utf8_lossy(&body).into_owned())
    }

    pub fn rerun(&self, run: i64, repo: &str, failed_only: bool) -> Result<()> {
        let action = if failed_only {
            "rerun-failed-jobs"
        } else {
            "rerun"
        };
        self.send(Request::new(
            "POST",
            format!("/repos/{repo}/actions/runs/{run}/{action}"),
        ))
        .map(drop)
    }

    pub fn rerun_job(&self, job: i64, repo: &str) -> Result<()> {
        self.send(Request::new(
            "POST",
            format!("/repos/{repo}/actions/jobs/{job}/rerun"),
        ))
        .map(drop)
    }

    pub fn cancel(&self, run: i64, repo: &str) -> Result<()> {
        self.send(Request::new(
            "POST",
            format!("/repos/{repo}/actions/runs/{run}/cancel"),
        ))
        .map(drop)
    }

    pub fn dispatch(
        &self,
        workflow: i64,
        repo: &str,
        branch: &str,
        inputs: &HashMap<String, String>,
    ) -> Result<()> {
        let inputs: Map<String, Value> =
            inputs.iter().map(|(k, v)| (k.clone(), json!(v))).collect();
        let path = format!("/repos/{repo}/actions/workflows/{workflow}/dispatches");
        self.send(Request::new("POST", path).body(json!({ "ref": branch, "inputs": inputs })))
            .map(drop)
    }

    /// The run a dispatch started, once GitHub lists it.
    pub fn started_run(&self, workflow: i64, repo: &str, since: Date) -> Option<Run> {
        for attempt in 0..8 {
            std::thread::sleep(std::time::Duration::from_secs(if attempt == 0 {
                2
            } else {
                3
            }));
            let found = self.runs(repo, 10).ok().and_then(|runs| {
                runs.into_iter().find(|r| {
                    r.workflow_id == Some(workflow)
                        && r.event == "workflow_dispatch"
                        && r.created_at >= since - chrono::Duration::seconds(10)
                })
            });
            if found.is_some() {
                return found;
            }
        }
        None
    }

    pub fn repository_counts(&self, name: &str) -> Result<(i64, i64)> {
        let summary = self
            .repository_summary(repo_variables(name)?)?
            .ok_or_else(|| api_error("Repository not found."))?;
        Ok((summary.open_prs, summary.open_issues))
    }

    fn repository_summary(&self, variables: Value) -> Result<Option<Repo>> {
        let query = format!(
                "query($owner: String!, $name: String!) {{ repository(owner: $owner, name: $name) {{ {} }} }}",
                queries::REPO_FIELDS
            );
        let data = self.graphql(&query, variables)?;
        Ok(repo(&data["repository"]))
    }

    // Search

    /// The one repository or item a typed reference names.
    pub fn resolve(&self, reference: &crate::quick::Reference) -> Result<SearchResults> {
        let variables = json!({ "owner": reference.owner, "name": reference.name });
        let Some(number) = reference.number else {
            return Ok(SearchResults {
                repos: self.repository_summary(variables)?.into_iter().collect(),
                items: Vec::new(),
            });
        };
        let query = format!(
            "query($owner: String!, $name: String!) {{ repository(owner: $owner, name: $name) {{ \
             item: issueOrPullRequest(number: {number}) {{ {} }} }} }}",
            queries::ITEM_FIELDS
        );
        let data = self.graphql(&query, variables)?;
        let items = item(&data["repository"]["item"])
            .into_iter()
            .filter(|i| reference.matches(i))
            .collect();
        Ok(SearchResults {
            repos: Vec::new(),
            items,
        })
    }

    pub fn search_everything(&self, typed: &str) -> Result<SearchResults> {
        let mut variables = Map::new();
        let mut parts = Vec::new();
        let only_items = typed
            .to_lowercase()
            .split_whitespace()
            .any(|w| ["is:pr", "is:issue", "type:pr", "type:issue"].contains(&w));
        let fields = queries::ITEM_FIELDS;
        if only_items {
            variables.insert("typed".into(), json!(typed));
            parts.push(format!(
                "typed: search(query: $typed, type: ISSUE, first: 12) {{ nodes {{ {fields} }} }}"
            ));
        } else {
            variables.insert("repoQuery".into(), json!(typed));
            variables.insert("prQuery".into(), json!(format!("{typed} is:pr")));
            variables.insert("issueQuery".into(), json!(format!("{typed} is:issue")));
            parts.push(format!(
                "repos: search(query: $repoQuery, type: REPOSITORY, first: 6) {{ nodes {{ ... on Repository {{ {} }} }} }}",
                queries::REPO_FIELDS
            ));
            parts.push(format!(
                "prs: search(query: $prQuery, type: ISSUE, first: 6) {{ nodes {{ {fields} }} }}"
            ));
            parts.push(format!("issues: search(query: $issueQuery, type: ISSUE, first: 6) {{ nodes {{ {fields} }} }}"));
        }
        if let Some(reference) = crate::quick::Reference::parse(typed, None) {
            if let (Some(number), true) = (
                reference.number,
                typed.contains('#') && !typed.contains(' '),
            ) {
                variables.insert("owner".into(), json!(reference.owner));
                variables.insert("name".into(), json!(reference.name));
                parts.push(format!(
                    "reference: repository(owner: $owner, name: $name) {{ issueOrPullRequest(number: {number}) {{ {fields} }} }}"
                ));
            }
        }
        let mut names: Vec<&String> = variables.keys().collect();
        names.sort();
        let declarations: Vec<String> = names.iter().map(|n| format!("${n}: String!")).collect();
        let query = format!(
            "query({}) {{\n{}\n}}",
            declarations.join(", "),
            parts.join("\n")
        );
        let answer = self.graphql_answer(&query, Value::Object(variables))?;
        let data = &answer["data"];
        if data.is_null() {
            let message = answer["errors"][0]["message"]
                .as_str()
                .or_else(|| answer["message"].as_str());
            return Err(api_error(
                message.unwrap_or("Unexpected response from GitHub."),
            ));
        }
        let mut results = SearchResults {
            repos: nodes(&data["repos"]).filter_map(repo).collect(),
            items: Vec::new(),
        };
        let mut found: Vec<WorkItem> = item(&data["reference"]["issueOrPullRequest"])
            .into_iter()
            .collect();
        for key in ["typed", "prs", "issues"] {
            found.extend(nodes(&data[key]).filter_map(item));
        }
        for item in found {
            if !results.items.iter().any(|i| i.id == item.id) {
                results.items.push(item);
            }
        }
        Ok(results)
    }
}
