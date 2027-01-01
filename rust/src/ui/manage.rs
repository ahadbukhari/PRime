//! Looking after a repository: branches, tags, comparing them, and its settings.

use super::commits::{file_diffs, short};
use super::controls::*;
use super::form::*;
use super::theme::th;
use crate::app::state::{Route, Selection};
use crate::app::Main;
use crate::github::{api_error, Client, Error, Request};
use crate::model::*;
use gpui_kit::*;
use serde_json::{json, Value};

/// Makes a branch or tag at whatever `from` names: a branch, a tag or a commit.
fn create_ref(c: &Client, repo: &str, kind: &str, name: &str, from: &str) -> Result<(), Error> {
    let found = c.get(format!("/repos/{repo}/commits/{}", escape(from, "")))?;
    let sha = s(&found["sha"]);
    if sha.is_empty() {
        return Err(api_error(format!("There is nothing called “{from}”.")));
    }
    let body = json!({ "ref": format!("refs/{kind}/{name}"), "sha": sha });
    c.send(Request::new("POST", format!("/repos/{repo}/git/refs")).body(body))
        .map(drop)
}

/// Git's own rules are longer; these catch what people type by mistake.
fn ref_name_is_valid(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with(['-', '/'])
        && !name.ends_with(['/', '.'])
        && !name.contains("..")
        && !name
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || "~^:?*[\\".contains(c))
}

fn change(c: &Client, path: String, body: Value) -> Result<(), Error> {
    c.send(Request::new("PATCH", path).body(body)).map(drop)
}

impl Main {
    pub(super) fn branches_tab(&mut self, repo: &str, cx: &mut Context<Self>) -> AnyElement {
        let section = self.refs_section;
        let tabs = self.segments(
            "refs",
            &[(0u8, "Branches"), (1, "Tags"), (2, "Compare")],
            section,
            cx,
            |this, section, _, _| this.refs_section = section,
        );
        let body = match section {
            2 => self.compare_view(repo, cx),
            _ => self.refs_list(repo, section == 1, cx),
        };
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .child(div().flex().child(tabs))
            .child(body)
            .into_any_element()
    }

    fn default_branch(&self, repo: &str) -> String {
        self.store
            .repo_or_stub(repo)
            .default_branch
            .unwrap_or_else(|| "main".into())
    }

    fn refs_list(&mut self, repo: &str, tags: bool, cx: &mut Context<Self>) -> AnyElement {
        let kind = if tags { "tags" } else { "branches" };
        let path = format!("/repos/{repo}/{kind}?per_page=100");
        let (found, error) = self.want(&format!("{kind}:{repo}"), cx, move |c| c.get(path));
        let main = self.default_branch(repo);
        let new = {
            let (repo, main) = (repo.to_string(), main.clone());
            let title = if tags { "New tag" } else { "New branch" };
            self.small("ref-new", title, cx, move |this, window, cx| {
                this.new_ref(repo.clone(), tags, main.clone(), window, cx)
            })
        };
        let can_push = self.store.can_push(repo);
        let mut card = panel().child(heading(
            if tags { "Tags" } else { "Branches" },
            if can_push { vec![new] } else { vec![] },
        ));
        card = card.children(standing(&found, &error, "There are none."));
        let items = found.map(|f| rows(&f)).unwrap_or_default();
        if items.len() == 100 {
            card = card.child(faint("The first 100 are shown."));
        }
        for (index, item) in items.into_iter().enumerate() {
            let name = s(&item["name"]);
            let sha = s(&item["commit"]["sha"]);
            let is_main = !tags && name == main;
            let mut under = short(&sha).to_string();
            if is_main {
                under.push_str(" · default");
            }
            if item["protected"] == true {
                under.push_str(" · protected");
            }
            let mut buttons = Vec::new();
            let (at, commit) = (repo.to_string(), sha);
            buttons.push(
                self.small(("ref-commit", index), "Commit", cx, move |this, _, cx| {
                    this.open(Route::Commit(at.clone(), commit.clone()), cx)
                }),
            );
            if !is_main {
                let (at, base, head) = (repo.to_string(), main.clone(), name.clone());
                buttons.push(self.small(
                    ("ref-compare", index),
                    "Compare",
                    cx,
                    move |this, _, _| {
                        this.compared = Some((at.clone(), base.clone(), head.clone()));
                        this.refs_section = 2;
                    },
                ));
            }
            // GitHub keeps the default and protected branches; no button offers to try.
            if can_push && !is_main && item["protected"] != true {
                let (at, gone) = (repo.to_string(), name.clone());
                let path = format!(
                    "/repos/{repo}/git/refs/{}/{}",
                    if tags { "tags" } else { "heads" },
                    escape(&name, "/")
                );
                buttons.push(
                    self.small(("ref-delete", index), "Delete", cx, move |this, _, _| {
                        let (at, gone, path) = (at.clone(), gone.clone(), path.clone());
                        let text = format!("Delete {gone} from {at}?");
                        this.confirm("Delete", text, "Delete", move |this, cx| {
                            let (at, gone, path) = (at.clone(), gone.clone(), path.clone());
                            this.write(
                                cx,
                                "Deleted.",
                                move |c| c.send(Request::new("DELETE", path)).map(drop),
                                move |this, cx| {
                                    // The code page must not go on asking for it.
                                    if this.store.picked_branch.get(&at) == Some(&gone) {
                                        this.store.picked_branch.remove(&at);
                                    }
                                    this.reload(cx);
                                },
                            );
                        });
                    }),
                );
            }
            card = card.child(entry(name, under, buttons));
        }
        card.into_any_element()
    }

    fn new_ref(
        &mut self,
        repo: String,
        tag: bool,
        main: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.ask(
            if tag { "New tag" } else { "New branch" },
            "Create",
            "Start it from a branch, a tag or a commit.",
            vec![Ask::Line("NAME", String::new()), Ask::Line("FROM", main)],
            window,
            cx,
            move |this, answers, cx| {
                let (name, from) = (answers[0].clone(), answers[1].clone());
                if !ref_name_is_valid(&name) {
                    return this.sheet_failed("A name can’t be empty or have spaces or ~^:?*[\\.");
                }
                if from.is_empty() {
                    return this.sheet_failed("Say what to start it from.");
                }
                let repo = repo.clone();
                let kind = if tag { "tags" } else { "heads" };
                this.act(cx, "Created.", move |c| {
                    create_ref(c, &repo, kind, &name, &from)
                });
            },
        );
    }

    fn compare_view(&mut self, repo: &str, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let chosen = self
            .compared
            .clone()
            .filter(|(at, ..)| at == repo)
            .map(|(_, base, head)| (base, head));
        let (base, head) = chosen
            .clone()
            .unwrap_or_else(|| (self.default_branch(repo), String::new()));
        let pick = {
            let (repo, base, head) = (repo.to_string(), base.clone(), head.clone());
            self.small("compare-pick", "Choose…", cx, move |this, window, cx| {
                let repo = repo.clone();
                this.ask(
                    "Compare",
                    "Compare",
                    "Branches, tags or commits.",
                    vec![
                        Ask::Line("BASE", base.clone()),
                        Ask::Line("COMPARE", head.clone()),
                    ],
                    window,
                    cx,
                    move |this, answers, _| {
                        if answers[0].is_empty() || answers[1].is_empty() {
                            return this.sheet_failed("Fill in both.");
                        }
                        this.compared =
                            Some((repo.clone(), answers[0].clone(), answers[1].clone()));
                        this.sheet = None;
                    },
                );
            })
        };
        let Some((base, head)) = chosen else {
            return panel()
                .child(heading("Compare", vec![pick]))
                .child(muted(
                    "Choose two branches, tags or commits to see what differs.",
                ))
                .into_any_element();
        };
        let path = format!(
            "/repos/{repo}/compare/{}...{}?per_page=100",
            escape(&base, "/"),
            escape(&head, "/")
        );
        let (found, error) = self.want(&format!("compare:{repo}:{base}...{head}"), cx, move |c| {
            c.get(path)
        });
        let mut actions = vec![pick];
        let mut page = div().flex().flex_col().flex_none().gap(px(10.));
        let Some(found) = found else {
            return page
                .child(heading(&format!("{base} … {head}"), actions))
                .children(standing(&found, &error, ""))
                .into_any_element();
        };
        let ahead = found["ahead_by"].as_i64().unwrap_or(0);
        let behind = found["behind_by"].as_i64().unwrap_or(0);
        if ahead > 0 && self.store.can_push(repo) {
            let (repo, base, head) = (repo.to_string(), base.clone(), head.clone());
            actions.push(self.small(
                "compare-pr",
                "New pull request",
                cx,
                move |this, window, cx| {
                    this.open_pull_between(repo.clone(), base.clone(), head.clone(), window, cx)
                },
            ));
        }
        let files: Vec<ChangedFile> =
            serde_json::from_value(found["files"].clone()).unwrap_or_default();
        page = page
            .child(heading(&format!("{base} … {head}"), actions))
            .child(faint(format!(
                "{head} is {ahead} ahead and {behind} behind {base} · {} {} changed",
                files.len(),
                if files.len() == 1 { "file" } else { "files" }
            )));
        let commits = rows(&found["commits"]);
        if !commits.is_empty() {
            let mut card = panel().child(heading("Commits", Vec::new()));
            for (index, commit) in commits.iter().enumerate() {
                let (repo, sha) = (repo.to_string(), s(&commit["sha"]));
                let message = s(&commit["commit"]["message"]);
                let under = format!(
                    "{} · {} · {}",
                    short(&sha),
                    s(&commit["commit"]["author"]["name"]),
                    when(&commit["commit"]["author"]["date"])
                );
                let line = message.lines().next().unwrap_or_default().to_string();
                card = card.child(
                    self.pressable(("compare-commit", index), cx, move |this, _, cx| {
                        this.open(Route::Commit(repo.clone(), sha.clone()), cx)
                    })
                    .child(entry(line, under, Vec::new())),
                );
            }
            page = page.child(card);
        } else {
            page = page.child(
                muted(format!(
                    "There is nothing in {head} that {base} doesn’t have."
                ))
                .text_color(rgb(t.text_3)),
            );
        }
        page.children(file_diffs(&files)).into_any_element()
    }

    // Settings

    pub(super) fn settings_tab(&mut self, repo: &str, cx: &mut Context<Self>) -> AnyElement {
        let path = format!("/repos/{repo}");
        let (found, error) = self.want(&format!("repo:{repo}"), cx, move |c| c.get(path));
        let Some(found) = found else {
            return div()
                .children(standing(&found, &error, ""))
                .into_any_element();
        };
        if found["permissions"]["admin"] != true {
            return muted("Only the repository’s administrators can change its settings.")
                .into_any_element();
        }
        let path = format!("/repos/{repo}");
        let archived = found["archived"] == true;

        // General
        let edit = {
            let (path, now) = (path.clone(), found.clone());
            self.small("settings-edit", "Edit", cx, move |this, window, cx| {
                let path = path.clone();
                this.ask(
                    "Repository details",
                    "Save",
                    "",
                    vec![
                        Ask::Line("DESCRIPTION", s(&now["description"])),
                        Ask::Line("WEBSITE", s(&now["homepage"])),
                        Ask::Line("DEFAULT BRANCH", s(&now["default_branch"])),
                    ],
                    window,
                    cx,
                    move |this, answers, cx| {
                        if answers[2].is_empty() {
                            return this.sheet_failed("Name the default branch.");
                        }
                        let path = path.clone();
                        let body = json!({
                            "description": answers[0],
                            "homepage": answers[1],
                            "default_branch": answers[2],
                        });
                        this.act(cx, "Saved.", move |c| change(c, path, body));
                    },
                );
            })
        };
        let mut general = panel().child(heading("General", vec![edit]));
        for (label, key) in [
            ("Description", "description"),
            ("Website", "homepage"),
            ("Default branch", "default_branch"),
        ] {
            let value = s(&found[key]);
            let value = if value.is_empty() { "None" } else { &value };
            general = general.child(entry(label.into(), value.to_string(), Vec::new()));
        }

        // Features and merging
        let mut features = panel().child(heading("Features and merging", Vec::new()));
        for (index, (label, key)) in [
            ("Issues", "has_issues"),
            ("Projects", "has_projects"),
            ("Wiki", "has_wiki"),
            ("Discussions", "has_discussions"),
            ("Merge commits", "allow_merge_commit"),
            ("Squash merging", "allow_squash_merge"),
            ("Rebase merging", "allow_rebase_merge"),
            ("Auto-merge", "allow_auto_merge"),
            ("Delete branches once merged", "delete_branch_on_merge"),
        ]
        .into_iter()
        .enumerate()
        {
            if found[key].is_null() {
                continue;
            }
            let on = found[key] == true;
            let path = path.clone();
            let toggle = self.small(
                ("feature", index),
                if on { "Turn off" } else { "Turn on" },
                cx,
                move |this, _, cx| {
                    let path = path.clone();
                    this.act(cx, "Saved.", move |c| change(c, path, json!({ key: !on })));
                },
            );
            features = features.child(entry(
                label.into(),
                if on { "On" } else { "Off" }.into(),
                vec![toggle],
            ));
        }

        // What can't easily be undone
        let private = found["private"] == true;
        let mut danger = panel().child(heading("Danger zone", Vec::new()));
        let visibility = {
            let path = path.clone();
            let (button, to, question) = if private {
                (
                    "Make public",
                    "public",
                    format!(
                        "Make {repo} public? Anyone will be able to read its code and history."
                    ),
                )
            } else {
                (
                    "Make private",
                    "private",
                    format!("Make {repo} private? It loses its stars and watchers."),
                )
            };
            self.sure(
                "visibility",
                button,
                question,
                "Visibility changed.",
                cx,
                move |c| change(c, path.clone(), json!({ "visibility": to })),
            )
        };
        danger = danger.child(entry(
            "Visibility".into(),
            if private { "Private" } else { "Public" }.into(),
            vec![visibility],
        ));
        let archive = {
            let path = path.clone();
            let (button, question) = if archived {
                ("Unarchive", format!("Unarchive {repo}?"))
            } else {
                (
                    "Archive",
                    format!("Archive {repo}? It becomes read-only until unarchived."),
                )
            };
            self.sure("archive", button, question, "Saved.", cx, move |c| {
                change(c, path.clone(), json!({ "archived": !archived }))
            })
        };
        danger = danger.child(entry(
            "Archive".into(),
            if archived {
                "Archived, read-only"
            } else {
                "Active"
            }
            .into(),
            vec![archive],
        ));
        let delete = {
            let repo = repo.to_string();
            self.small(
                "delete-repo",
                "Delete repository",
                cx,
                move |this, window, cx| this.ask_to_delete(repo.clone(), window, cx),
            )
        };
        danger = danger.child(entry(
            "Delete".into(),
            "Removes the code, issues and history for good.".into(),
            vec![delete],
        ));

        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .child(general)
            .child(features)
            .child(danger)
            .into_any_element()
    }

    fn ask_to_delete(&mut self, repo: String, window: &mut Window, cx: &mut Context<Self>) {
        self.ask(
            "Delete repository",
            "Delete for good",
            format!("This can’t be undone. Type {repo} to confirm."),
            vec![Ask::Line("REPOSITORY", String::new())],
            window,
            cx,
            move |this, answers, cx| {
                if answers[0] != repo {
                    return this.sheet_failed("That isn’t the repository’s name.");
                }
                let (path, gone) = (format!("/repos/{repo}"), repo.clone());
                this.write(
                    cx,
                    "Repository deleted.",
                    move |c| {
                        c.send(Request::new("DELETE", path)).map(drop).map_err(|e| {
                            api_error(format!(
                                "{e} Deleting may need a sign-in with the delete_repo permission."
                            ))
                        })
                    },
                    move |this, cx| {
                        this.store.repos.retain(|r| r.full_name != gone);
                        this.settings.pinned.retain(|p| *p != gone);
                        this.save_settings();
                        this.show(Selection::Repositories, cx);
                        this.refresh(true, cx);
                    },
                );
            },
        );
        if let Some(form) = self.sheet_form() {
            form.danger = true;
        }
    }
}
