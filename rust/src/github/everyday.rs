//! Day to day work around a pull request or issue: editing what was said, applying suggestions,
//! what is left to do after a merge, commit history and new issues.

use super::parse::*;
use super::{api_error, Client, Request, Result};
use crate::model::*;
use crate::queries;
use serde_json::{json, Value};

const EXTRAS: &str = r#"query($id: ID!) {
  node(id: $id) {
    ... on PullRequest { isCrossRepository headRef { id name } repository { viewerPermission defaultBranchRef { name } } }
    ... on Issue { repository { viewerPermission } }
  }
}"#;

const SUGGESTION_PLACE: &str = r#"query($id: ID!, $pull: ID!) {
  thread: node(id: $id) { ... on PullRequestReviewThread { path line startLine diffSide isOutdated } }
  pull: node(id: $pull) { ... on PullRequest { headRefName headRefOid headRepository { nameWithOwner } } }
}"#;

const COMMIT_SUGGESTION: &str = r#"mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) { commit { oid } }
}"#;

const ISSUE_FORM: &str = r#"query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    labels(first: 100, orderBy: {field: NAME, direction: ASC}) { nodes { name color } }
    assignableUsers(first: 100) { nodes { login } }
    milestones(first: 50, states: OPEN) { nodes { number title } }
    issueTemplates { name title body labels(first: 20) { nodes { name } } assignees(first: 10) { nodes { login } } }
  }
}"#;

fn commit_summary(v: &Value) -> Commit {
    let message = text(&v["commit"]["message"]);
    Commit {
        sha: text(&v["sha"]),
        headline: message.lines().next().unwrap_or("").into(),
        author: v["author"]["login"]
            .as_str()
            .or_else(|| v["commit"]["author"]["name"].as_str())
            .unwrap_or("ghost")
            .into(),
        date: date(&v["commit"]["author"]["date"]),
    }
}

impl Client {
    /// What the viewer may do with an item beyond what the detail query says.
    pub(super) fn extras(&self, item: &WorkItem) -> Result<Extras> {
        let data = self.graphql(EXTRAS, json!({ "id": item.id }))?;
        let node = &data["node"];
        let repository = &node["repository"];
        let can_write = matches!(
            repository["viewerPermission"].as_str(),
            Some("ADMIN" | "MAINTAIN" | "WRITE")
        );
        // Only a finished branch of this repository, and never the default one.
        let branch = (item.kind == ItemKind::PullRequest
            && item.state != ItemState::Open
            && can_write
            && node["isCrossRepository"] == false
            && node["headRef"]["name"] != repository["defaultBranchRef"]["name"])
            .then(|| opt(&node["headRef"]["id"]).zip(opt(&node["headRef"]["name"])))
            .flatten();
        Ok(Extras { can_write, branch })
    }

    pub fn set_body(&self, item: &WorkItem, body: &str) -> Result<()> {
        let query = if item.kind == ItemKind::PullRequest {
            "mutation($id: ID!, $body: String!) { updatePullRequest(input: {pullRequestId: $id, body: $body}) { clientMutationId } }"
        } else {
            "mutation($id: ID!, $body: String!) { updateIssue(input: {id: $id, body: $body}) { clientMutationId } }"
        };
        self.graphql(query, json!({ "id": item.id, "body": body }))
            .map(drop)
    }

    pub fn edit_comment(&self, kind: CommentKind, id: &str, body: &str) -> Result<()> {
        let query = match kind {
            CommentKind::Talk => "mutation($id: ID!, $body: String!) { updateIssueComment(input: {id: $id, body: $body}) { clientMutationId } }",
            CommentKind::Review => "mutation($id: ID!, $body: String!) { updatePullRequestReview(input: {pullRequestReviewId: $id, body: $body}) { clientMutationId } }",
            CommentKind::Line => "mutation($id: ID!, $body: String!) { updatePullRequestReviewComment(input: {pullRequestReviewCommentId: $id, body: $body}) { clientMutationId } }",
        };
        self.graphql(query, json!({ "id": id, "body": body }))
            .map(drop)
    }

    pub fn delete_comment(&self, kind: CommentKind, id: &str) -> Result<()> {
        let query = match kind {
            CommentKind::Talk => "mutation($id: ID!) { deleteIssueComment(input: {id: $id}) { clientMutationId } }",
            CommentKind::Line => "mutation($id: ID!) { deletePullRequestReviewComment(input: {id: $id}) { clientMutationId } }",
            CommentKind::Review => return Err(api_error("GitHub doesn’t delete a submitted review.")),
        };
        self.graphql(query, json!({ "id": id })).map(drop)
    }

    /// Closes an issue saying why: "completed", "not_planned" or "duplicate".
    pub fn close_as(&self, item: &WorkItem, reason: &str) -> Result<()> {
        let path = format!("/repos/{}/issues/{}", item.repo, item.number);
        let body = json!({ "state": "closed", "state_reason": reason });
        self.send(Request::new("PATCH", path).body(body)).map(drop)
    }

    pub fn delete_branch(&self, ref_id: &str) -> Result<()> {
        self.graphql(
            "mutation($id: ID!) { deleteRef(input: {refId: $id}) { clientMutationId } }",
            json!({ "id": ref_id }),
        )
        .map(drop)
    }

    /// Opens the pull request that undoes a merged one.
    pub fn revert(&self, item: &WorkItem) -> Result<WorkItem> {
        let query = format!(
            "mutation($id: ID!) {{ revertPullRequest(input: {{pullRequestId: $id}}) {{ revertPullRequest {{ {} }} }} }}",
            queries::PULL_REQUEST_FIELDS
        );
        let data = self.graphql(&query, json!({ "id": item.id }))?;
        super::parse::item(&data["revertPullRequest"]["revertPullRequest"])
            .ok_or_else(|| api_error("Unexpected response from GitHub."))
    }

    /// Commits a reviewer's suggestion over the lines their thread is on.
    pub fn apply_suggestion(
        &self,
        item: &WorkItem,
        thread: &str,
        replacement: &str,
        author: &str,
    ) -> Result<()> {
        let data = self.graphql(SUGGESTION_PLACE, json!({ "id": thread, "pull": item.id }))?;
        let (thread, pull) = (&data["thread"], &data["pull"]);
        let head = text(&pull["headRefOid"]);
        if thread["isOutdated"] == true
            || thread["diffSide"] != "RIGHT"
            || item.head_sha.as_deref() != Some(head.as_str())
        {
            return Err(api_error(
                "The pull request has changed since this was suggested. Refresh and look again.",
            ));
        }
        let (Some(repo), Some(path), Some(end)) = (
            opt(&pull["headRepository"]["nameWithOwner"]),
            opt(&thread["path"]),
            thread["line"].as_i64(),
        ) else {
            return Err(api_error("The suggested lines can no longer be found."));
        };
        let start = thread["startLine"].as_i64().unwrap_or(end);
        let address = format!("/repos/{repo}/contents/{}?ref={head}", escape(&path, "/"));
        let file = self.send(Request::new("GET", address).raw())?;
        let file = String::from_utf8(file).map_err(|_| api_error("That file isn’t text."))?;
        let changed = replace_lines(&file, start, end, replacement)
            .ok_or_else(|| api_error("The suggested lines can no longer be found."))?;
        let input = json!({
            "branch": { "repositoryNameWithOwner": repo, "branchName": text(&pull["headRefName"]) },
            "expectedHeadOid": head,
            "message": { "headline": format!("Apply suggestion from @{author}") },
            "fileChanges": { "additions": [{ "path": path, "contents": base64(changed.as_bytes()) }] },
        });
        self.graphql(COMMIT_SUGGESTION, json!({ "input": input }))
            .map(drop)
    }

    // History

    /// A pull request's commits, oldest first. GitHub lists at most 250.
    pub fn pull_commits(&self, item: &WorkItem) -> Result<Vec<Commit>> {
        let mut all = Vec::new();
        for page in 1..=3 {
            let data = self.get(format!(
                "/repos/{}/pulls/{}/commits?per_page=100&page={page}",
                item.repo, item.number
            ))?;
            let batch = data.as_array().cloned().unwrap_or_default();
            all.extend(batch.iter().map(commit_summary));
            if batch.len() < 100 {
                break;
            }
        }
        Ok(all)
    }

    /// A branch's commits, newest first, `pages` pages of 50.
    pub fn history(&self, repo: &str, branch: &str, pages: usize) -> Result<Vec<Commit>> {
        let from = if branch == "HEAD" {
            String::new()
        } else {
            format!("&sha={}", escape(branch, ""))
        };
        let mut all = Vec::new();
        for page in 1..=pages.max(1) {
            let data = self.get(format!(
                "/repos/{repo}/commits?per_page={HISTORY_PAGE}&page={page}{from}"
            ))?;
            let batch = data.as_array().cloned().unwrap_or_default();
            all.extend(batch.iter().map(commit_summary));
            if batch.len() < HISTORY_PAGE {
                break;
            }
        }
        Ok(all)
    }

    pub fn commit_detail(&self, repo: &str, sha: &str) -> Result<CommitDetail> {
        let data = self.get(format!("/repos/{repo}/commits/{}", escape(sha, "")))?;
        Ok(CommitDetail {
            commit: commit_summary(&data),
            message: text(&data["commit"]["message"]),
            additions: int(&data["stats"]["additions"]),
            deletions: int(&data["stats"]["deletions"]),
            files: serde_json::from_value(data["files"].clone()).unwrap_or_default(),
        })
    }

    // New issues

    pub fn issue_form(&self, repo: &str) -> Result<IssueForm> {
        let (owner, name) = repo.split_once('/').unwrap_or_default();
        let data = self.graphql(ISSUE_FORM, json!({ "owner": owner, "name": name }))?;
        let repository = &data["repository"];
        let names = |v: &Value, key: &str| nodes(v).map(|n| text(&n[key])).collect::<Vec<_>>();
        Ok(IssueForm {
            labels: nodes(&repository["labels"])
                .map(|l| (text(&l["name"]), text(&l["color"])))
                .collect(),
            assignees: names(&repository["assignableUsers"], "login"),
            milestones: nodes(&repository["milestones"])
                .map(|m| (int(&m["number"]), text(&m["title"])))
                .collect(),
            templates: repository["issueTemplates"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|t| IssueTemplate {
                    name: text(&t["name"]),
                    title: text(&t["title"]),
                    body: text(&t["body"]),
                    labels: names(&t["labels"], "name"),
                    assignees: names(&t["assignees"], "login"),
                })
                .collect(),
        })
    }

    pub fn create_issue(&self, repo: &str, issue: &NewIssue) -> Result<()> {
        let body = serde_json::to_value(issue).map_err(|e| api_error(e.to_string()))?;
        self.send(Request::new("POST", format!("/repos/{repo}/issues")).body(body))
            .map(drop)
    }
}
