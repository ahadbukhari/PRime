//! Planning: how issues relate, their type, fields and milestone, and a project's items.

use super::controls::*;
use super::form::*;
use crate::app::Main;
use crate::github::{Client, Error, Request};
use crate::model::*;
use gpui_kit::*;
use serde_json::{json, Value};

const ISSUE: &str = r#"query($id: ID!, $owner: String!, $name: String!) {
  node(id: $id) {
    ... on Issue {
      issueType { id name }
      parent { id number title repository { nameWithOwner } }
      subIssues(first: 100) { nodes { id number title state repository { nameWithOwner } } }
      blockedBy(first: 50) { nodes { id number title state repository { nameWithOwner } } }
      blocking(first: 50) { nodes { id number title state repository { nameWithOwner } } }
      issueFieldValues(first: 30) { nodes {
        __typename
        ... on IssueFieldTextValue { value field { ... on IssueFieldText { id } } }
        ... on IssueFieldNumberValue { number: value field { ... on IssueFieldNumber { id } } }
        ... on IssueFieldDateValue { value field { ... on IssueFieldDate { id } } }
        ... on IssueFieldSingleSelectValue { value: name field { ... on IssueFieldSingleSelect { id } } }
        ... on IssueFieldMultiSelectValue { value field { ... on IssueFieldMultiSelect { id } } }
      } }
    }
  }
  repository(owner: $owner, name: $name) {
    issueTypes(first: 30) { nodes { id name isEnabled } }
    issueFields(first: 30) { nodes {
      __typename
      ... on IssueFieldText { id name }
      ... on IssueFieldNumber { id name }
      ... on IssueFieldDate { id name }
      ... on IssueFieldSingleSelect { id name options { id name } }
      ... on IssueFieldMultiSelect { id name options { id name } }
    } }
  }
}"#;

pub const PROJECT_FIELDS: &str = r#"query($id: ID!) {
  node(id: $id) { ... on ProjectV2 { fields(first: 50) { nodes {
    ... on ProjectV2FieldCommon { id name dataType }
    ... on ProjectV2SingleSelectField { options { id name } }
    ... on ProjectV2IterationField { configuration { iterations { id title } } }
  } } } }
}"#;

/// The id of the issue or pull request typed as "12", "#12" or "owner/name#12".
fn find(c: &Client, typed: &str, here: &str) -> Result<String, Error> {
    let typed = typed
        .trim()
        .trim_start_matches(&format!("https://{}/", crate::github::web_host()))
        .replace("/issues/", "#")
        .replace("/pull/", "#");
    let (repo, number) = typed.split_once('#').unwrap_or(("", &typed));
    let repo = if repo.is_empty() { here } else { repo };
    let (true, Ok(number)) = (is_repository_name(repo), number.parse::<u64>()) else {
        return Err(crate::github::api_error(
            "Type a number such as #12, or owner/name#12.",
        ));
    };
    let found = c.get(format!("/repos/{repo}/issues/{number}"))?;
    Ok(s(&found["node_id"]))
}

fn mutate(c: &Client, name: &str, input_type: &str, input: Value) -> Result<(), Error> {
    let query = format!(
        "mutation($input: {input_type}!) {{ {name}(input: $input) {{ clientMutationId }} }}"
    );
    c.graphql(&query, json!({ "input": input })).map(drop)
}

/// What the folded card says: "Bug · 3.0 · 1 of 2 sub-issues done · blocked by 1".
fn summary(detail: &ItemDetail, node: &Value) -> String {
    let count = |key: &str| rows(&node[key]["nodes"]).len();
    let mut parts = Vec::new();
    if !node["issueType"].is_null() {
        parts.push(s(&node["issueType"]["name"]));
    }
    if let Some(milestone) = &detail.milestone {
        parts.push(format!("Milestone {milestone}"));
    }
    if !node["parent"].is_null() {
        parts.push(format!("Part of #{}", s(&node["parent"]["number"])));
    }
    if count("subIssues") > 0 {
        let done = rows(&node["subIssues"]["nodes"])
            .iter()
            .filter(|i| i["state"] == "CLOSED")
            .count();
        parts.push(format!("{done} of {} sub-issues done", count("subIssues")));
    }
    if count("blockedBy") > 0 {
        parts.push(format!("Blocked by {}", count("blockedBy")));
    }
    if count("blocking") > 0 {
        parts.push(format!("Blocking {}", count("blocking")));
    }
    if parts.is_empty() {
        "Milestone, type and relationships".into()
    } else {
        parts.join(" · ")
    }
}

impl Main {
    /// Type, fields, milestone and the issues around this one.
    pub(super) fn planning_card(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> Div {
        let item = detail.item.clone();
        // A pull request has only the milestone, which needs no folding.
        if item.kind != ItemKind::Issue {
            return panel().child(self.milestone_row(detail, cx));
        }
        let (owner, name) = item.repo.split_once('/').unwrap_or_default();
        let variables = json!({ "id": item.id, "owner": owner, "name": name });
        let (found, error) = self.want(&format!("issue:{}", item.id), cx, move |c| {
            c.graphql(ISSUE, variables)
        });
        let Some(found) = found else {
            return panel().children(standing(&found, &error, ""));
        };
        let node = found["node"].clone();
        // Folded to one line until asked for, so the description stays near the top.
        let open = self.planning_open;
        let toggle = self.small(
            "planning-toggle",
            if open { "Hide" } else { "Details" },
            cx,
            move |this, _, _| this.planning_open = !open,
        );
        if !open {
            return panel().child(heading(&summary(detail, &node), vec![toggle]));
        }
        let mut card = panel()
            .child(heading("Details and relationships", vec![toggle]))
            .child(self.milestone_row(detail, cx));
        let can_write = detail.extras.can_write;

        // Type: only organisations set them up.
        let types: Vec<Value> = rows(&found["repository"]["issueTypes"]["nodes"])
            .into_iter()
            .filter(|t| t["isEnabled"] != false)
            .collect();
        if !types.is_empty() {
            let current = s(&node["issueType"]["name"]);
            let edit = can_write.then(|| {
                let (id, types) = (item.id.clone(), types.clone());
                let chosen = s(&node["issueType"]["id"]);
                self.small("issue-type", "Change type", cx, move |this, window, cx| {
                    let mut choices = vec![(String::new(), "None".to_string())];
                    choices.extend(types.iter().map(|t| (s(&t["id"]), s(&t["name"]))));
                    let id = id.clone();
                    this.ask(
                        "Issue type",
                        "Save",
                        "",
                        vec![Ask::Pick(String::new(), choices, chosen.clone())],
                        window,
                        cx,
                        move |this, answers, cx| {
                            let kind = (!answers[0].is_empty()).then(|| answers[0].clone());
                            let input = json!({ "issueId": id, "issueTypeId": kind });
                            this.act(cx, "Saved.", move |c| {
                                mutate(
                                    c,
                                    "updateIssueIssueType",
                                    "UpdateIssueIssueTypeInput",
                                    input,
                                )
                            });
                        },
                    );
                })
            });
            let text = if current.is_empty() { "None" } else { &current };
            card = card.child(entry(
                format!("Type: {text}"),
                String::new(),
                edit.into_iter().collect(),
            ));
        }

        let values = rows(&node["issueFieldValues"]["nodes"]);
        for (index, field) in rows(&found["repository"]["issueFields"]["nodes"])
            .into_iter()
            .enumerate()
        {
            let value = values
                .iter()
                .find(|v| v["field"]["id"] == field["id"])
                .map(|v| {
                    if v["number"].is_null() {
                        s(&v["value"])
                    } else {
                        s(&v["number"])
                    }
                })
                .unwrap_or_default();
            let edit = can_write.then(|| {
                let (issue, field, now) = (item.id.clone(), field.clone(), value.clone());
                self.small(
                    ("issue-field", index),
                    "Set",
                    cx,
                    move |this, window, cx| {
                        this.ask_issue_field(issue.clone(), &field, now.clone(), window, cx)
                    },
                )
            });
            let shown = if value.is_empty() { "None" } else { &value };
            card = card.child(entry(
                format!("{}: {shown}", s(&field["name"])),
                String::new(),
                edit.into_iter().collect(),
            ));
        }

        // Relationships
        let parent = &node["parent"];
        if !parent.is_null() {
            card = card.child(entry(
                format!("Parent: #{} {}", s(&parent["number"]), s(&parent["title"])),
                s(&parent["repository"]["nameWithOwner"]),
                Vec::new(),
            ));
        }
        for (key, title, add, mutation, input_type, other) in [
            (
                "subIssues",
                "Sub-issues",
                "addSubIssue",
                "removeSubIssue",
                "RemoveSubIssueInput",
                "subIssueId",
            ),
            (
                "blockedBy",
                "Blocked by",
                "addBlockedBy",
                "removeBlockedBy",
                "RemoveBlockedByInput",
                "blockingIssueId",
            ),
            (
                "blocking",
                "Blocking",
                "blocking",
                "removeBlockedBy",
                "RemoveBlockedByInput",
                "blockingIssueId",
            ),
        ] {
            let found = rows(&node[key]["nodes"]);
            let button = can_write.then(|| {
                let (id, repo) = (item.id.clone(), item.repo.clone());
                self.small(add, "Add", cx, move |this, window, cx| {
                    let (id, repo) = (id.clone(), repo.clone());
                    this.ask(
                        title,
                        "Add",
                        "An issue number such as #12, or owner/name#12.",
                        vec![Ask::Line("ISSUE", String::new())],
                        window,
                        cx,
                        move |this, answers, cx| {
                            let (id, repo, typed) = (id.clone(), repo.clone(), answers[0].clone());
                            this.act(cx, "Added.", move |c| {
                                let other = find(c, &typed, &repo)?;
                                match add {
                                    "addSubIssue" => mutate(
                                        c,
                                        add,
                                        "AddSubIssueInput",
                                        json!({ "issueId": id, "subIssueId": other }),
                                    ),
                                    // "This blocks that" is said of the other issue.
                                    "blocking" => mutate(
                                        c,
                                        "addBlockedBy",
                                        "AddBlockedByInput",
                                        json!({ "issueId": other, "blockingIssueId": id }),
                                    ),
                                    _ => mutate(
                                        c,
                                        add,
                                        "AddBlockedByInput",
                                        json!({ "issueId": id, "blockingIssueId": other }),
                                    ),
                                }
                            });
                        },
                    );
                })
            });
            if found.is_empty() && !can_write {
                continue;
            }
            card = card.child(heading(title, button.into_iter().collect()));
            for (index, related) in found.into_iter().enumerate() {
                let remove = can_write.then(|| {
                    let (here, there) = (item.id.clone(), s(&related["id"]));
                    let input = if key == "blocking" {
                        json!({ "issueId": there, other: here })
                    } else {
                        json!({ "issueId": here, other: there })
                    };
                    self.small((mutation, index * 10 + key.len()), "Remove", cx, {
                        move |this, _, cx| {
                            let input = input.clone();
                            this.act(cx, "Removed.", move |c| {
                                mutate(c, mutation, input_type, input)
                            });
                        }
                    })
                });
                card = card.child(entry(
                    format!("#{} {}", s(&related["number"]), s(&related["title"])),
                    format!(
                        "{} · {}",
                        s(&related["repository"]["nameWithOwner"]),
                        s(&related["state"]).to_lowercase()
                    ),
                    remove.into_iter().collect(),
                ));
            }
        }
        card
    }

    fn ask_issue_field(
        &mut self,
        issue: String,
        field: &Value,
        now: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let kind = s(&field["__typename"]);
        let id = s(&field["id"]);
        let options = rows(&field["options"]);
        let ask = match kind.as_str() {
            "IssueFieldSingleSelect" => {
                let chosen = options
                    .iter()
                    .find(|o| s(&o["name"]) == now)
                    .map(|o| s(&o["id"]))
                    .unwrap_or_default();
                let mut choices = vec![(String::new(), "None".to_string())];
                choices.extend(options.iter().map(|o| (s(&o["id"]), s(&o["name"]))));
                Ask::Pick(String::new(), choices, chosen)
            }
            _ => Ask::Line("VALUE", now),
        };
        let note = match kind.as_str() {
            "IssueFieldDate" => "A date as YYYY-MM-DD. Leave empty to clear.",
            "IssueFieldMultiSelect" => "Option names separated by commas. Leave empty to clear.",
            _ => "Leave empty to clear.",
        };
        self.ask(
            s(&field["name"]),
            "Save",
            note,
            vec![ask],
            window,
            cx,
            move |this, answers, cx| {
                let typed = answers[0].clone();
                let mut change = json!({ "fieldId": id });
                if typed.is_empty() {
                    change["delete"] = json!(true);
                } else {
                    match kind.as_str() {
                        "IssueFieldNumber" => match typed.parse::<f64>() {
                            Ok(number) => change["numberValue"] = json!(number),
                            Err(_) => return this.sheet_failed("Type a number."),
                        },
                        "IssueFieldDate" => change["dateValue"] = json!(typed),
                        "IssueFieldSingleSelect" => change["singleSelectOptionId"] = json!(typed),
                        "IssueFieldMultiSelect" => {
                            let mut chosen = Vec::new();
                            for name in typed.split(',').map(str::trim).filter(|n| !n.is_empty()) {
                                let option = options
                                    .iter()
                                    .find(|o| s(&o["name"]).eq_ignore_ascii_case(name));
                                match option {
                                    Some(o) => chosen.push(s(&o["id"])),
                                    None => {
                                        return this
                                            .sheet_failed(format!("There is no option “{name}”."))
                                    }
                                }
                            }
                            change["multiSelectOptionIds"] = json!(chosen);
                        }
                        _ => change["textValue"] = json!(typed),
                    }
                }
                let input = json!({ "issueId": issue, "issueFields": [change] });
                this.act(cx, "Saved.", move |c| {
                    mutate(c, "setIssueFieldValue", "SetIssueFieldValueInput", input)
                });
            },
        );
    }

    fn milestone_row(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> Div {
        let item = detail.item.clone();
        let current = detail.milestone.clone();
        let edit = detail.extras.can_write.then(|| {
            let (repo, number) = (item.repo.clone(), item.number);
            let key = format!("milestones:{repo}");
            let path = format!("/repos/{repo}/milestones?state=open&per_page=100");
            let (found, _) = self.want(&key, cx, move |c| c.get(path));
            let now = current.clone().unwrap_or_default();
            self.small("milestone", "Set milestone", cx, move |this, window, cx| {
                let milestones = found.as_ref().map(rows).unwrap_or_default();
                let chosen = milestones
                    .iter()
                    .find(|m| s(&m["title"]) == now)
                    .map(|m| s(&m["number"]))
                    .unwrap_or_default();
                let mut choices = vec![(String::new(), "None".to_string())];
                choices.extend(milestones.iter().map(|m| (s(&m["number"]), s(&m["title"]))));
                let repo = repo.clone();
                this.ask(
                    "Milestone",
                    "Save",
                    "",
                    vec![Ask::Pick(String::new(), choices, chosen)],
                    window,
                    cx,
                    move |this, answers, cx| {
                        let path = format!("/repos/{repo}/issues/{number}");
                        let body = json!({ "milestone": answers[0].parse::<u64>().ok() });
                        this.act(cx, "Saved.", move |c| {
                            c.send(Request::new("PATCH", path).body(body)).map(drop)
                        });
                    },
                );
            })
        });
        entry(
            format!("Milestone: {}", current.as_deref().unwrap_or("None")),
            String::new(),
            edit.into_iter().collect(),
        )
    }

    // Projects

    /// Adding an existing issue or pull request, or a draft, to the project on show.
    pub(super) fn project_adders(&mut self, project: &str, cx: &mut Context<Self>) -> Div {
        let repo = self
            .store
            .project_info
            .get(project)
            .and_then(|i| i.value.as_ref())
            .and_then(|i| i.repositories.first().cloned())
            .unwrap_or_default();
        let id = project.to_string();
        let add = self.small("project-add", "Add item", cx, move |this, window, cx| {
            let (id, repo) = (id.clone(), repo.clone());
            this.ask(
                "Add an issue or pull request",
                "Add",
                "Paste its address, or type owner/name#12.",
                vec![Ask::Line("ISSUE OR PULL REQUEST", String::new())],
                window,
                cx,
                move |this, answers, cx| {
                    let (id, repo, typed) = (id.clone(), repo.clone(), answers[0].clone());
                    this.act(cx, "Added.", move |c| {
                        let content = find(c, &typed, &repo)?;
                        let input = json!({ "projectId": id, "contentId": content });
                        mutate(
                            c,
                            "addProjectV2ItemById",
                            "AddProjectV2ItemByIdInput",
                            input,
                        )
                    });
                },
            );
        });
        let id = project.to_string();
        let draft = self.small("project-draft", "New draft", cx, move |this, window, cx| {
            let id = id.clone();
            this.ask(
                "New draft item",
                "Create",
                "",
                vec![
                    Ask::Line("TITLE", String::new()),
                    Ask::Area("DESCRIPTION", String::new()),
                ],
                window,
                cx,
                move |this, answers, cx| {
                    if answers[0].is_empty() {
                        return this.sheet_failed("Give it a title.");
                    }
                    let input = json!({ "projectId": id, "title": answers[0], "body": answers[1] });
                    this.act(cx, "Draft added.", move |c| {
                        mutate(
                            c,
                            "addProjectV2DraftIssue",
                            "AddProjectV2DraftIssueInput",
                            input,
                        )
                    });
                },
            );
        });
        div().flex().gap(px(8.)).child(add).child(draft)
    }

    /// The buttons under a card whose menu is open: edit a field, or take it off the board.
    pub(super) fn card_tools(
        &mut self,
        index: usize,
        project: &str,
        card: &str,
        cx: &mut Context<Self>,
    ) -> Div {
        let id = json!({ "id": project });
        let (found, error) = self.want(&format!("projfields:{project}"), cx, move |c| {
            c.graphql(PROJECT_FIELDS, id)
        });
        let mut row = div().flex().flex_wrap().gap(px(5.)).child(faint("Set"));
        row = row.children(error.map(faint));
        let fields = found
            .map(|f| rows(&f["node"]["fields"]["nodes"]))
            .unwrap_or_default();
        let editable = ["TEXT", "NUMBER", "DATE", "SINGLE_SELECT", "ITERATION"];
        for (at, field) in fields.into_iter().enumerate() {
            // The status is changed by moving the card.
            if !editable.contains(&s(&field["dataType"]).as_str()) || field["name"] == "Status" {
                continue;
            }
            let (project, card) = (project.to_string(), card.to_string());
            row = row.child(self.small(
                ("card-field", index * 100 + at),
                s(&field["name"]),
                cx,
                move |this, window, cx| {
                    this.moving_card = None;
                    this.ask_card_field(project.clone(), card.clone(), &field, window, cx)
                },
            ));
        }
        let (project, card) = (project.to_string(), card.to_string());
        row.child(self.small(
            ("card-remove", index),
            "Remove from project",
            cx,
            move |this, _, _| {
                let input = json!({ "projectId": project, "itemId": card });
                this.confirm(
                    "Remove",
                    "Take this item off the project? A draft is deleted for good.",
                    "Remove",
                    move |this, cx| {
                        let input = input.clone();
                        this.act(cx, "Removed.", move |c| {
                            mutate(c, "deleteProjectV2Item", "DeleteProjectV2ItemInput", input)
                        });
                    },
                );
            },
        ))
    }

    fn ask_card_field(
        &mut self,
        project: String,
        card: String,
        field: &Value,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let kind = s(&field["dataType"]);
        let id = s(&field["id"]);
        let choices: Vec<(String, String)> = match kind.as_str() {
            "SINGLE_SELECT" => rows(&field["options"])
                .iter()
                .map(|o| (s(&o["id"]), s(&o["name"])))
                .collect(),
            "ITERATION" => rows(&field["configuration"]["iterations"])
                .iter()
                .map(|o| (s(&o["id"]), s(&o["title"])))
                .collect(),
            _ => Vec::new(),
        };
        let ask = if choices.is_empty() {
            Ask::Line("VALUE", String::new())
        } else {
            let mut all = vec![(String::new(), "Clear".to_string())];
            all.extend(choices);
            Ask::Pick(String::new(), all, String::new())
        };
        self.ask(
            s(&field["name"]),
            "Save",
            if matches!(kind.as_str(), "SINGLE_SELECT" | "ITERATION") {
                ""
            } else if kind == "DATE" {
                "A date as YYYY-MM-DD. Leave empty to clear."
            } else {
                "Leave empty to clear."
            },
            vec![ask],
            window,
            cx,
            move |this, answers, cx| {
                let typed = answers[0].clone();
                let mut input = json!({ "projectId": project, "itemId": card, "fieldId": id });
                if typed.is_empty() {
                    this.act(cx, "Cleared.", move |c| {
                        mutate(
                            c,
                            "clearProjectV2ItemFieldValue",
                            "ClearProjectV2ItemFieldValueInput",
                            input,
                        )
                    });
                    return;
                }
                input["value"] = match kind.as_str() {
                    "NUMBER" => match typed.parse::<f64>() {
                        Ok(number) => json!({ "number": number }),
                        Err(_) => return this.sheet_failed("Type a number."),
                    },
                    "DATE" => json!({ "date": typed }),
                    "SINGLE_SELECT" => json!({ "singleSelectOptionId": typed }),
                    "ITERATION" => json!({ "iterationId": typed }),
                    _ => json!({ "text": typed }),
                };
                this.act(cx, "Saved.", move |c| {
                    mutate(
                        c,
                        "updateProjectV2ItemFieldValue",
                        "UpdateProjectV2ItemFieldValueInput",
                        input,
                    )
                });
            },
        );
    }
}
