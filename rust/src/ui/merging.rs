//! Merge queues, stacks of pull requests, and asking Copilot to review.

use super::controls::*;
use super::form::*;
use super::theme::th;
use crate::app::state::Route;
use crate::app::Main;
use crate::github::Request;
use crate::model::*;
use gpui_kit::*;
use serde_json::{json, Value};

const MERGING: &str = r#"query($id: ID!) {
  node(id: $id) { ... on PullRequest {
    isInMergeQueue isMergeQueueEnabled
    mergeQueueEntry { position state }
    stack { number size entries(first: 50) { nodes { position pullRequest { id number title state } } } }
  } }
}"#;

impl Main {
    /// What the queue and the stack say about an open pull request.
    pub(super) fn merging(&mut self, item: &WorkItem, cx: &mut Context<Self>) -> Value {
        let id = json!({ "id": item.id });
        let (found, _) = self.want(&format!("merge:{}", item.id), cx, move |c| {
            c.graphql(MERGING, id)
        });
        found.map(|f| f["node"].clone()).unwrap_or_default()
    }

    /// The queue's buttons and the stack's members, under the merge buttons.
    pub(super) fn merging_rows(
        &mut self,
        item: &WorkItem,
        state: &Value,
        can_write: bool,
        cx: &mut Context<Self>,
    ) -> Vec<AnyElement> {
        let t = th();
        let mut out = Vec::new();
        let mut actions = div().flex().flex_wrap().items_center().gap(px(8.));
        if state["isInMergeQueue"] == true {
            let entry = &state["mergeQueueEntry"];
            actions = actions.child(chip(
                format!(
                    "In the merge queue · position {} · {}",
                    s(&entry["position"]),
                    s(&entry["state"]).replace('_', " ").to_lowercase()
                ),
                Some(t.amber),
            ));
            if can_write {
                let id = item.id.clone();
                actions = actions.child(self.sure(
                    "dequeue",
                    "Remove from queue",
                    format!("Take {} out of the merge queue?", item.reference()),
                    "Removed from the queue.",
                    cx,
                    move |c| {
                        c.graphql(
                            "mutation($id: ID!) { dequeuePullRequest(input: {id: $id}) { clientMutationId } }",
                            json!({ "id": id }),
                        )
                        .map(drop)
                    },
                ));
            }
        } else if state["isMergeQueueEnabled"] == true && can_write && !item.is_draft {
            let (id, head) = (item.id.clone(), item.head_sha.clone());
            actions = actions.child(self.sure(
                "enqueue",
                "Add to merge queue",
                format!("Add {} to the merge queue?", item.reference()),
                "Added to the merge queue.",
                cx,
                move |c| {
                    c.graphql(
                        "mutation($id: ID!, $head: GitObjectID) { enqueuePullRequest(input: {pullRequestId: $id, expectedHeadOid: $head}) { clientMutationId } }",
                        json!({ "id": id, "head": head }),
                    )
                    .map(drop)
                },
            ));
        }
        let path = format!(
            "/repos/{}/pulls/{}/copilot-code-review",
            item.repo, item.number
        );
        actions = actions.child(self.small(
            "copilot",
            "Request Copilot review",
            cx,
            move |this, _, cx| {
                let path = path.clone();
                this.act(cx, "Copilot was asked to review.", move |c| {
                    c.send(Request::new("POST", path).body(json!({}))).map(drop)
                });
            },
        ));
        out.push(actions.into_any_element());
        let stack = &state["stack"];
        if !stack.is_null() {
            let mut card = div().flex().flex_col().child(faint(format!(
                "Stack #{} · {} pull requests · merging one also merges those below it",
                s(&stack["number"]),
                s(&stack["size"])
            )));
            for (index, member) in rows(&stack["entries"]["nodes"]).into_iter().enumerate() {
                let pull = member["pullRequest"].clone();
                let here = pull["id"] == item.id.as_str();
                let text = format!(
                    "{}. #{} {} · {}{}",
                    s(&member["position"]),
                    s(&pull["number"]),
                    s(&pull["title"]),
                    s(&pull["state"]).to_lowercase(),
                    if here { " (this one)" } else { "" }
                );
                let (repo, number) = (item.repo.clone(), pull["number"].as_i64());
                card = card.child(
                    self.pressable(("stack", index), cx, move |this, _, cx| {
                        let Some(number) = number else { return };
                        let repo = repo.clone();
                        this.fetch(
                            cx,
                            move |c| c.item(ItemKind::PullRequest, number, &repo),
                            |this, result, cx| match result {
                                Ok(item) => this.open(Route::Item(Box::new(item)), cx),
                                Err(message) => this.banner = Some(message),
                            },
                        );
                    })
                    .truncate()
                    .child(text),
                );
            }
            out.push(card.into_any_element());
        }
        out
    }
}
