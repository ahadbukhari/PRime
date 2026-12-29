//! Discussions, and what GitHub's security scanning found.

use super::controls::*;
use super::conversation::markdown;
use super::form::*;
use super::theme::th;
use crate::app::state::Route;
use crate::app::Main;
use crate::github::{Client, Error, Request};
use gpui_kit::*;
use serde_json::{json, Value};

const DISCUSSIONS: &str = r#"query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    id hasDiscussionsEnabled
    discussionCategories(first: 25) { nodes { id name } }
    discussions(first: 40, orderBy: {field: UPDATED_AT, direction: DESC}) {
      nodes { id title number updatedAt closed isAnswered upvoteCount author { login } category { name } comments { totalCount } }
    }
  }
}"#;

const DISCUSSION: &str = r#"query($id: ID!) {
  node(id: $id) { ... on Discussion {
    id title body url createdAt upvoteCount viewerHasUpvoted viewerCanUpvote author { login }
    comments(first: 50) { totalCount nodes {
      id body createdAt isAnswer viewerCanMarkAsAnswer viewerCanUnmarkAsAnswer author { login }
      replies(first: 30) { nodes { id body createdAt author { login } } }
    } }
  } }
}"#;

fn mutate(c: &Client, query: &str, variables: Value) -> Result<(), Error> {
    c.graphql(query, variables).map(drop)
}

impl Main {
    pub(super) fn discussions_tab(&mut self, repo: &str, cx: &mut Context<Self>) -> AnyElement {
        let (owner, name) = repo.split_once('/').unwrap_or_default();
        let asked = json!({ "owner": owner, "name": name });
        let (found, error) = self.want(&format!("disc:{repo}"), cx, move |c| {
            c.graphql(DISCUSSIONS, asked)
        });
        let Some(found) = found else {
            return div()
                .children(standing(&found, &error, ""))
                .into_any_element();
        };
        let repository = &found["repository"];
        if repository["hasDiscussionsEnabled"] == false {
            return muted("Discussions are turned off for this repository.").into_any_element();
        }
        let id = s(&repository["id"]);
        let categories: Vec<(String, String)> = rows(&repository["discussionCategories"]["nodes"])
            .iter()
            .map(|c| (s(&c["id"]), s(&c["name"])))
            .collect();
        let new = self.small("new-discussion", "New discussion", cx, move |this, window, cx| {
            let (id, categories) = (id.clone(), categories.clone());
            let first = categories.first().map(|c| c.0.clone()).unwrap_or_default();
            this.ask(
                "New discussion",
                "Start discussion",
                "",
                vec![
                    Ask::Pick("CATEGORY".into(), categories, first),
                    Ask::Line("TITLE", String::new()),
                    Ask::Area("BODY", String::new()),
                ],
                window,
                cx,
                move |this, answers, cx| {
                    if answers[1].is_empty() || answers[2].trim().is_empty() {
                        return this.sheet_failed("Give it a title and something to say.");
                    }
                    let variables = json!({ "input": {
                        "repositoryId": id, "categoryId": answers[0],
                        "title": answers[1], "body": answers[2],
                    } });
                    this.act(cx, "Discussion started.", move |c| {
                        mutate(c, "mutation($input: CreateDiscussionInput!) { createDiscussion(input: $input) { clientMutationId } }", variables)
                    });
                },
            );
        });
        let found = rows(&repository["discussions"]["nodes"]);
        let mut card = panel().child(heading("Discussions", vec![new]));
        if found.is_empty() {
            card = card.child(muted("No discussions yet."));
        }
        for (index, item) in found.into_iter().enumerate() {
            let (repo, id) = (repo.to_string(), s(&item["id"]));
            let answered = if item["isAnswered"] == true {
                " · answered"
            } else {
                ""
            };
            let under = format!(
                "{} · {} · {} comments · ↑{} · {}{answered}",
                s(&item["category"]["name"]),
                s(&item["author"]["login"]),
                s(&item["comments"]["totalCount"]),
                s(&item["upvoteCount"]),
                when(&item["updatedAt"]),
            );
            card = card.child(
                self.pressable(("discussion", index), cx, move |this, _, cx| {
                    this.open(Route::Discussion(repo.clone(), id.clone()), cx)
                })
                .child(entry(s(&item["title"]), under, Vec::new())),
            );
        }
        card.into_any_element()
    }

    pub(super) fn discussion_page(
        &mut self,
        repo: &str,
        id: &str,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let asked = json!({ "id": id });
        let (found, error) = self.want(&format!("discussion:{id}"), cx, move |c| {
            c.graphql(DISCUSSION, asked)
        });
        let mut page = div()
            .id("discussion-page")
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .gap(px(10.))
            .p(px(14.))
            .overflow_y_scroll();
        let Some(found) = found else {
            return page
                .children(standing(&found, &error, ""))
                .into_any_element();
        };
        let node = &found["node"];
        let url = s(&node["url"]);
        let open = self.button(
            "discussion-web",
            Btn::square("open", "Open on GitHub"),
            cx,
            move |_, _, cx| cx.open_url(&url),
        );
        let mut actions = Vec::new();
        if node["viewerCanUpvote"] == true {
            let (subject, up) = (id.to_string(), node["viewerHasUpvoted"] == true);
            let text = format!("↑ {}", s(&node["upvoteCount"]));
            actions.push(
                self.button("upvote", Btn::new(text).on(up), cx, move |this, _, cx| {
                    let variables = json!({ "id": subject });
                    this.act(cx, "", move |c| {
                        let name = if up { "removeUpvote" } else { "addUpvote" };
                        let query = format!("mutation($id: ID!) {{ {name}(input: {{subjectId: $id}}) {{ clientMutationId }} }}");
                        mutate(c, &query, variables)
                    });
                })
                .into_any_element(),
            );
        }
        actions.push(open.into_any_element());
        page = page
            .child(heading(&s(&node["title"]), actions))
            .child(faint(format!(
                "{repo} · {} · {}",
                s(&node["author"]["login"]),
                when(&node["createdAt"])
            )))
            .child(panel().child(markdown("discussion-body", &s(&node["body"]))));
        let discussion = id.to_string();
        for (index, comment) in rows(&node["comments"]["nodes"]).into_iter().enumerate() {
            let comment_id = s(&comment["id"]);
            let mut buttons = Vec::new();
            let (to, under) = (discussion.clone(), comment_id.clone());
            buttons.push(self.small(
                ("disc-reply", index),
                "Reply",
                cx,
                move |this, window, cx| {
                    this.reply_in_discussion(to.clone(), Some(under.clone()), window, cx)
                },
            ));
            let answer = comment["isAnswer"] == true;
            if comment["viewerCanMarkAsAnswer"] == true
                || comment["viewerCanUnmarkAsAnswer"] == true
            {
                let target = comment_id.clone();
                let text = if answer {
                    "Unmark answer"
                } else {
                    "Mark as answer"
                };
                buttons.push(self.small(("disc-answer", index), text, cx, move |this, _, cx| {
                    let variables = json!({ "id": target });
                    this.act(cx, "Saved.", move |c| {
                        let name = if answer {
                            "unmarkDiscussionCommentAsAnswer"
                        } else {
                            "markDiscussionCommentAsAnswer"
                        };
                        let query = format!("mutation($id: ID!) {{ {name}(input: {{id: $id}}) {{ clientMutationId }} }}");
                        mutate(c, &query, variables)
                    });
                }));
            }
            let head = format!(
                "{} · {}{}",
                s(&comment["author"]["login"]),
                when(&comment["createdAt"]),
                if answer { " · ✓ Answer" } else { "" }
            );
            let mut card = panel()
                .child(heading(&head, buttons))
                .child(markdown(("disc-comment", index), &s(&comment["body"])));
            for (at, reply) in rows(&comment["replies"]["nodes"]).into_iter().enumerate() {
                card = card.child(
                    div()
                        .pl(px(20.))
                        .border_l_2()
                        .border_color(rgba(t.line))
                        .child(faint(format!(
                            "{} · {}",
                            s(&reply["author"]["login"]),
                            when(&reply["createdAt"])
                        )))
                        .child(markdown(
                            ("disc-reply-body", index * 1000 + at),
                            &s(&reply["body"]),
                        )),
                );
            }
            page = page.child(card);
        }
        let to = discussion.clone();
        let comment = self.small(
            "disc-comment-new",
            "Add a comment",
            cx,
            move |this, window, cx| this.reply_in_discussion(to.clone(), None, window, cx),
        );
        page.child(div().flex().child(comment)).into_any_element()
    }

    fn reply_in_discussion(
        &mut self,
        discussion: String,
        under: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.ask(
            "Comment",
            "Comment",
            "",
            vec![Ask::Area("", String::new())],
            window,
            cx,
            move |this, answers, cx| {
                if answers[0].trim().is_empty() {
                    return this.sheet_failed("Write something first.");
                }
                let variables = json!({ "input": {
                    "discussionId": discussion, "replyToId": under, "body": answers[0],
                } });
                this.act(cx, "Comment posted.", move |c| {
                    mutate(c, "mutation($input: AddDiscussionCommentInput!) { addDiscussionComment(input: $input) { clientMutationId } }", variables)
                });
            },
        );
    }

    /// Open alerts from Dependabot, code scanning and secret scanning.
    pub(super) fn security_tab(&mut self, repo: &str, cx: &mut Context<Self>) -> AnyElement {
        let section = self.security_section;
        let tabs = self.segments(
            "security",
            &[(0u8, "Dependabot"), (1, "Code scanning"), (2, "Secrets")],
            section,
            cx,
            |this, section, _, _| this.security_section = section,
        );
        let kind = ["dependabot", "code-scanning", "secret-scanning"][section as usize % 3];
        // A found secret is never asked for.
        let hide = if section == 2 {
            "&hide_secret=true"
        } else {
            ""
        };
        let path = format!("/repos/{repo}/{kind}/alerts?state=open&per_page=100{hide}");
        let (found, error) = self.want(&format!("sec:{kind}:{repo}"), cx, move |c| c.get(path));
        let mut card = panel().children(standing(&found, &error, "No open alerts."));
        if error.is_some() {
            card = card.child(faint(
                "This needs the feature turned on for the repository, and admin or security access.",
            ));
        }
        for (index, alert) in found
            .map(|f| rows(&f))
            .unwrap_or_default()
            .iter()
            .enumerate()
        {
            let (title, under) = match section {
                0 => (
                    s(&alert["security_advisory"]["summary"]),
                    format!(
                        "{} · {} · {}",
                        s(&alert["security_advisory"]["severity"]),
                        s(&alert["dependency"]["package"]["name"]),
                        s(&alert["dependency"]["manifest_path"]),
                    ),
                ),
                1 => (
                    s(&alert["rule"]["description"]),
                    format!(
                        "{} · {}:{}",
                        s(&alert["rule"]["severity"]),
                        s(&alert["most_recent_instance"]["location"]["path"]),
                        s(&alert["most_recent_instance"]["location"]["start_line"]),
                    ),
                ),
                _ => (
                    s(&alert["secret_type_display_name"]),
                    format!("found {}", when(&alert["created_at"])),
                ),
            };
            let url = s(&alert["html_url"]);
            let open = self.button(
                ("alert-web", index),
                Btn::square("open", "Open on GitHub"),
                cx,
                move |_, _, cx| cx.open_url(&url),
            );
            let path = format!("/repos/{repo}/{kind}/alerts/{}", s(&alert["number"]));
            let dismiss = self.small(
                ("alert-dismiss", index),
                "Dismiss",
                cx,
                move |this, window, cx| this.dismiss_alert(section, path.clone(), window, cx),
            );
            card = card.child(entry(title, under, vec![dismiss, open.into_any_element()]));
        }
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .child(div().flex().child(tabs))
            .child(card)
            .into_any_element()
    }

    fn dismiss_alert(
        &mut self,
        section: u8,
        path: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let reasons: &[(&str, &str)] = match section {
            0 => &[
                ("tolerable_risk", "Tolerable risk"),
                ("fix_started", "Fix started"),
                ("not_used", "Not used"),
                ("inaccurate", "Inaccurate"),
                ("no_bandwidth", "No bandwidth"),
            ],
            1 => &[
                ("won't fix", "Won’t fix"),
                ("false positive", "False positive"),
                ("used in tests", "Used in tests"),
            ],
            _ => &[
                ("revoked", "Revoked"),
                ("false_positive", "False positive"),
                ("used_in_tests", "Used in tests"),
                ("wont_fix", "Won’t fix"),
            ],
        };
        let choices: Vec<(String, String)> = reasons
            .iter()
            .map(|(a, b)| (a.to_string(), b.to_string()))
            .collect();
        let first = choices[0].0.clone();
        self.ask(
            "Dismiss alert",
            "Dismiss",
            "",
            vec![Ask::Pick("REASON".into(), choices, first)],
            window,
            cx,
            move |this, answers, cx| {
                let path = path.clone();
                let body = if section == 2 {
                    json!({ "state": "resolved", "resolution": answers[0] })
                } else {
                    json!({ "state": "dismissed", "dismissed_reason": answers[0] })
                };
                this.act(cx, "Alert dismissed.", move |c| {
                    c.send(Request::new("PATCH", path).body(body)).map(drop)
                });
            },
        );
    }
}
