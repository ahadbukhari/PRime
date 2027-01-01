//! A pull request or issue with everything said about it.

use super::parse::*;
use super::{api_error, Client, Result};
use crate::model::*;
use crate::queries;
use serde_json::{json, Value};

fn reactions(v: &Value) -> Vec<Reaction> {
    v.as_array()
        .into_iter()
        .flatten()
        .filter_map(|g| {
            let count = int(&g["reactors"]["totalCount"]);
            (count > 0).then(|| Reaction {
                content: text(&g["content"]),
                count,
                mine: flag(&g["viewerHasReacted"]),
            })
        })
        .collect()
}

fn comment(v: &Value) -> Comment {
    Comment {
        id: text(&v["id"]),
        author: author(&v["author"]),
        body: text(&v["body"]),
        created_at: date(&v["createdAt"]),
        review_state: opt(&v["state"]),
        association: opt(&v["authorAssociation"]),
        url: text(&v["url"]),
        reactions: reactions(&v["reactionGroups"]),
        threads: Vec::new(),
    }
}

fn thread(v: &Value) -> Option<ReviewThread> {
    let comments: Vec<Comment> = nodes(&v["comments"]).map(comment).collect();
    let first = nodes(&v["comments"]).next()?;
    Some(ReviewThread {
        id: text(&v["id"]),
        path: text(&v["path"]),
        line: v["line"].as_i64().or_else(|| v["originalLine"].as_i64()),
        side: if v["diffSide"] == "LEFT" {
            Side::Left
        } else {
            Side::Right
        },
        can_reply: flag(&v["viewerCanReply"]),
        can_resolve: flag(&v["viewerCanResolve"]),
        can_unresolve: flag(&v["viewerCanUnresolve"]),
        resolved: flag(&v["isResolved"]),
        outdated: flag(&v["isOutdated"]),
        diff_hunk: text(&first["diffHunk"]),
        comments,
    })
}

/// A requested reviewer: who they are shown as, and what GitHub calls them in a request.
fn named(v: &Value) -> Option<(String, String)> {
    let shown = opt(&v["login"]).or_else(|| opt(&v["name"]))?;
    let id = match (v["slug"].as_str(), v["login"].as_str()) {
        (Some(slug), _) => format!("{TEAM_PREFIX}{slug}"),
        (None, Some(login)) if v["__typename"] == "Bot" => format!("{login}[bot]"),
        (None, Some(login)) => login.to_string(),
        _ => return None,
    };
    Some((shown, id))
}

fn entry(
    v: &Value,
    threads: &mut std::collections::HashMap<String, Vec<ReviewThread>>,
) -> Option<Entry> {
    let id = opt(&v["id"])?;
    let kind = v["__typename"].as_str()?;
    match kind {
        "IssueComment" | "PullRequestReview" => {
            let mut said = comment(v);
            if kind == "PullRequestReview" {
                said.threads = threads.remove(&id).unwrap_or_default();
                let state = said.review_state.as_deref();
                if state == Some("PENDING")
                    || (said.body.is_empty()
                        && said.threads.is_empty()
                        && !matches!(state, Some("APPROVED" | "CHANGES_REQUESTED")))
                {
                    return None;
                }
            }
            Some(Entry::Comment(said))
        }
        "PullRequestCommit" => {
            let commit = &v["commit"];
            let author = &commit["author"];
            Some(Entry::Commit(CommitEntry {
                id,
                sha: text(&commit["abbreviatedOid"]),
                headline: text(&commit["messageHeadline"]),
                author: author["user"]["login"]
                    .as_str()
                    .or_else(|| author["name"].as_str())
                    .unwrap_or("ghost")
                    .into(),
                date: date(&commit["committedDate"]),
                url: text(&commit["url"]),
                status: CiStatus::rollup(commit["statusCheckRollup"]["state"].as_str()),
            }))
        }
        _ => {
            let oid = |v: &Value| {
                v["abbreviatedOid"]
                    .as_str()
                    .unwrap_or("unknown")
                    .to_string()
            };
            let mut url = String::new();
            let said = match kind {
                "MergedEvent" => format!(
                    "merged commit {} into {}",
                    oid(&v["mergeCommit"]),
                    v["mergeRefName"].as_str().unwrap_or("the base branch")
                ),
                "ClosedEvent" if v["stateReason"] == "NOT_PLANNED" => {
                    "closed this as not planned".into()
                }
                "ClosedEvent" => "closed this".into(),
                "ReopenedEvent" => "reopened this".into(),
                "ReviewRequestedEvent" => format!(
                    "requested a review from {}",
                    named(&v["requestedReviewer"]).map_or("a team".into(), |n| n.0)
                ),
                "HeadRefForcePushedEvent" => {
                    format!(
                        "force-pushed from {} to {}",
                        oid(&v["beforeCommit"]),
                        oid(&v["afterCommit"])
                    )
                }
                "ReadyForReviewEvent" => "marked this ready for review".into(),
                "ConvertToDraftEvent" => "converted this to a draft".into(),
                "LabeledEvent" => format!("added the {} label", opt(&v["label"]["name"])?),
                "UnlabeledEvent" => format!("removed the {} label", opt(&v["label"]["name"])?),
                "AssignedEvent" => format!("assigned {}", named(&v["assignee"])?.0),
                "UnassignedEvent" => format!("unassigned {}", named(&v["assignee"])?.0),
                "RenamedTitleEvent" => format!(
                    "changed the title from “{}” to “{}”",
                    text(&v["previousTitle"]),
                    text(&v["currentTitle"])
                ),
                "CrossReferencedEvent" => {
                    let source = &v["source"];
                    let number = source["number"].as_i64()?;
                    url = text(&source["url"]);
                    format!(
                        "mentioned this in {} #{number}: {}",
                        text(&source["repository"]["nameWithOwner"]),
                        text(&source["title"])
                    )
                }
                _ => return None,
            };
            Some(Entry::Event(Event {
                id,
                kind: kind.into(),
                label: v["label"]["name"].as_str().map(|_| label(&v["label"])),
                text: said,
                actor: author(&v["actor"]),
                date: date(&v["createdAt"]),
                url,
            }))
        }
    }
}

fn entries(node: &Value) -> Vec<Entry> {
    let timeline: Vec<&Value> = nodes(&node["timelineItems"]).collect();
    let reviews: std::collections::HashSet<&str> = timeline
        .iter()
        .filter(|n| n["__typename"] == "PullRequestReview" && n["state"] != "PENDING")
        .filter_map(|n| n["id"].as_str())
        .collect();
    let mut inside: std::collections::HashMap<String, Vec<ReviewThread>> = Default::default();
    let mut loose = Vec::new();
    for dto in nodes(&node["reviewThreads"]) {
        let Some(found) = thread(dto) else { continue };
        match nodes(&dto["comments"])
            .next()
            .and_then(|c| c["pullRequestReview"]["id"].as_str())
        {
            Some(review) if reviews.contains(review) => {
                inside.entry(review.into()).or_default().push(found)
            }
            _ => loose.push(Entry::Thread(found)),
        }
    }
    let mut result: Vec<Entry> = timeline
        .iter()
        .filter_map(|n| entry(n, &mut inside))
        .chain(loose)
        .collect();
    result.sort_by_key(Entry::date);
    result
}

fn reviewers(node: &Value) -> Vec<Reviewer> {
    let mut result: Vec<Reviewer> = nodes(&node["reviewRequests"])
        .filter_map(|n| named(&n["requestedReviewer"]))
        .map(|(login, request_id)| Reviewer {
            login,
            state: "REQUESTED".into(),
            request_id,
        })
        .collect();
    for review in nodes(&node["latestReviews"]).filter(|r| r["state"] != "PENDING") {
        if let Some((login, request_id)) = named(&review["author"]) {
            if !result.iter().any(|r| r.login == login) {
                result.push(Reviewer {
                    login,
                    state: text(&review["state"]),
                    request_id,
                });
            }
        }
    }
    result
}

fn check(v: &Value) -> Option<Check> {
    opt(&v["id"])?;
    let name = opt(&v["name"]).or_else(|| opt(&v["context"]))?;
    let outcome = v["conclusion"]
        .as_str()
        .or_else(|| v["state"].as_str())
        .or_else(|| v["status"].as_str())
        .unwrap_or("");
    let status = match outcome {
        "SUCCESS" | "NEUTRAL" | "SKIPPED" => CiStatus::Success,
        "FAILURE" | "ERROR" | "TIMED_OUT" | "CANCELLED" | "STARTUP_FAILURE" | "ACTION_REQUIRED" => {
            CiStatus::Failure
        }
        _ => CiStatus::Pending,
    };
    let mut words = outcome.replace('_', " ").to_lowercase();
    if let Some(first) = words.get_mut(..1) {
        first.make_ascii_uppercase();
    }
    Some(Check {
        name,
        status,
        outcome: words,
        url: v["detailsUrl"]
            .as_str()
            .or_else(|| v["targetUrl"].as_str())
            .unwrap_or("")
            .into(),
    })
}

fn management(node: &Value, item: &WorkItem) -> Management {
    let repository = &node["repository"];
    if item.kind != ItemKind::PullRequest || flag(&repository["isArchived"]) {
        return Management::default();
    }
    let open = item.state == ItemState::Open;
    let can = |key: &str| flag(&node[key]);
    let auto_merge = node["autoMergeRequest"]["mergeMethod"]
        .as_str()
        .and_then(|m| {
            let method = MergeMethod::ALL
                .into_iter()
                .find(|x| x.raw().eq_ignore_ascii_case(m))?;
            Some((method, opt(&node["autoMergeRequest"]["enabledBy"]["login"])))
        });
    let triage = matches!(
        repository["viewerPermission"].as_str(),
        Some("ADMIN" | "MAINTAIN" | "WRITE" | "TRIAGE")
    );
    Management {
        can_edit_title: can("viewerCanUpdate"),
        can_request_reviews: open && triage,
        can_assign: can("viewerCanAssign"),
        can_label: can("viewerCanLabel"),
        can_mark_ready: open && item.is_draft && can("viewerCanUpdate"),
        can_convert_to_draft: open && !item.is_draft && can("viewerCanUpdate"),
        can_update_branch: open && can("viewerCanUpdateBranch"),
        can_enable_auto_merge: open
            && auto_merge.is_none()
            && flag(&repository["autoMergeAllowed"])
            && can("viewerCanEnableAutoMerge")
            && !item.merge_methods.is_empty(),
        can_disable_auto_merge: open && auto_merge.is_some() && can("viewerCanDisableAutoMerge"),
        auto_merge: if open { auto_merge } else { None },
    }
}

/// Puts the older entries of `key` in front of those already read.
fn prepend(node: &mut Value, key: &str, older: &Value) {
    let mut joined = older["nodes"].as_array().cloned().unwrap_or_default();
    joined.extend(node[key]["nodes"].as_array().cloned().unwrap_or_default());
    node[key]["nodes"] = Value::Array(joined);
    node[key]["pageInfo"] = older["pageInfo"].clone();
}

fn earlier(backlog: &Value) -> Option<String> {
    flag(&backlog["pageInfo"]["hasPreviousPage"]).then(|| text(&backlog["pageInfo"]["startCursor"]))
}

impl Client {
    pub fn detail(&self, item_id: &str, depth: Depth) -> Result<ItemDetail> {
        let mut node = self.graphql(queries::ITEM_DETAIL, json!({ "id": item_id }))?["node"].take();
        let Some(item) = item(&node) else {
            return Err(api_error("This item is no longer available."));
        };
        for (pages, key, query) in [
            (
                depth.timeline_pages,
                "timelineItems",
                queries::EARLIER_TIMELINE,
            ),
            (
                depth.thread_pages,
                "reviewThreads",
                queries::EARLIER_THREADS,
            ),
        ] {
            for _ in 1..pages.max(1) {
                let Some(cursor) = earlier(&node[key]) else {
                    break;
                };
                let older = self.graphql(query, json!({ "id": item_id, "before": cursor }))?;
                if older["node"][key].is_null() {
                    break;
                }
                prepend(&mut node, key, &older["node"][key]);
            }
        }
        self.all_replies(&mut node)?;

        let contexts = nodes(&node["checkCommits"])
            .next()
            .map(|n| n["commit"]["statusCheckRollup"]["contexts"].clone())
            .unwrap_or_default();
        let mut checks: Vec<Check> = nodes(&contexts).filter_map(check).collect();
        checks.sort_by_key(|c| match c.status {
            CiStatus::Failure => 0,
            CiStatus::Pending => 1,
            CiStatus::Success => 2,
            CiStatus::None => 3,
        });
        let logins = |v: &Value| nodes(v).map(author).collect::<Vec<_>>();
        let mut opening = comment(&node);
        opening.created_at = opening.created_at.or(item.updated_at);
        // The node's `state` is the pull request's, not a review's.
        opening.review_state = None;
        let count = |key: &str| node[key]["nodes"].as_array().map_or(0, |a| a.len() as i64);
        let mut detail = ItemDetail {
            opening,
            timeline: entries(&node),
            reviewers: reviewers(&node),
            assignees: logins(&node["assignees"]),
            participants: logins(&node["participants"]),
            milestone: opt(&node["milestone"]["title"]),
            management: management(&node, &item),
            truncated: earlier(&node["timelineItems"]).is_some(),
            unloaded_checks: (int(&contexts["totalCount"])
                - contexts["nodes"].as_array().map_or(0, |a| a.len() as i64))
            .max(0),
            checks,
            ..ItemDetail::default()
        };
        if earlier(&node["reviewThreads"]).is_some() {
            detail.unloaded_threads =
                (int(&node["reviewThreads"]["totalCount"]) - count("reviewThreads")).max(0);
        }
        if item.kind == ItemKind::PullRequest {
            let (files, full) = self.files(&item, depth.file_pages)?;
            detail.total_files = int(&node["changedFiles"]).max(files.len() as i64);
            detail.can_load_more_files = full && depth.file_pages < MAX_FILE_PAGES;
            detail.files = files;
            // The diff is worth showing even if the ticks can't be read.
            detail.viewed = self.viewed_states(&item, depth.file_pages).ok();
        }
        // The page is worth showing even if this can't be read.
        detail.extras = self.extras(&item).unwrap_or_default();
        detail.item = item;
        Ok(detail)
    }

    /// Threads arrive with their first replies only.
    fn all_replies(&self, node: &mut Value) -> Result<()> {
        let Some(threads) = node["reviewThreads"]["nodes"].as_array_mut() else {
            return Ok(());
        };
        for thread in threads.iter_mut().filter(|t| !t.is_null()) {
            let mut after = next(&thread["comments"]);
            while let Some(cursor) = after {
                let page = self.graphql(
                    queries::LATER_REPLIES,
                    json!({ "id": thread["id"], "after": cursor }),
                )?;
                let comments = &page["node"]["comments"];
                if let Some(all) = thread["comments"]["nodes"].as_array_mut() {
                    all.extend(nodes(comments).cloned());
                }
                after = next(comments);
            }
        }
        Ok(())
    }

    /// The changed files, and whether the last page asked for was filled.
    fn files(&self, item: &WorkItem, pages: usize) -> Result<(Vec<ChangedFile>, bool)> {
        let mut result = Vec::new();
        for page in 1..=pages {
            let path = format!(
                "/repos/{}/pulls/{}/files?per_page=100&page={page}",
                item.repo, item.number
            );
            let batch: Vec<ChangedFile> = self.decode(super::Request::new("GET", path))?;
            let size = batch.len();
            result.extend(batch);
            if size < 100 {
                return Ok((result, false));
            }
        }
        Ok((result, true))
    }

    fn viewed_states(
        &self,
        item: &WorkItem,
        pages: usize,
    ) -> Result<std::collections::HashMap<String, String>> {
        let mut result = std::collections::HashMap::new();
        let mut cursor: Option<String> = None;
        for _ in 0..pages {
            let mut variables = json!({ "id": item.id });
            if let Some(cursor) = &cursor {
                variables["cursor"] = json!(cursor);
            }
            let files = self.graphql(queries::VIEWED_FILES, variables)?["node"]["files"].take();
            for file in nodes(&files) {
                result.insert(text(&file["path"]), text(&file["viewerViewedState"]));
            }
            cursor = next(&files);
            if cursor.is_none() {
                break;
            }
        }
        Ok(result)
    }

    pub fn set_viewed(&self, viewed: bool, path: &str, item_id: &str) -> Result<()> {
        let query = if viewed {
            queries::MARK_VIEWED
        } else {
            queries::UNMARK_VIEWED
        };
        self.graphql(query, json!({ "id": item_id, "path": path }))
            .map(drop)
    }

    pub fn set_reaction(&self, content: &str, subject: &str, added: bool) -> Result<()> {
        let query = if added {
            queries::ADD_REACTION
        } else {
            queries::REMOVE_REACTION
        };
        self.graphql(query, json!({ "subject": subject, "content": content }))
            .map(drop)
    }
}
