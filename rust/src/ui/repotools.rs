//! Work on a repository itself: searching and editing its code, blame, starring, watching,
//! forking, creating one, and looking after its releases.

use super::controls::*;
use super::form::*;
use super::theme::th;
use crate::app::state::{RepoTab, Route};
use crate::app::Main;
use crate::github::{api_error, Client, Error, Request};
use crate::model::Asset;
use crate::model::*;
use gpui_kit::*;
use serde_json::{json, Value};

const MINE: &str = r#"query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) { viewerHasStarred viewerSubscription viewerPermission }
}"#;

pub const BLAME: &str = r#"query($owner: String!, $name: String!, $ref: String!, $path: String!) {
  repository(owner: $owner, name: $name) { object(expression: $ref) { ... on Commit {
    blame(path: $path) { ranges { startingLine endingLine commit { oid messageHeadline committedDate author { name user { login } } } } }
  } } }
}"#;

pub const HEAD: &str = r#"query($owner: String!, $name: String!, $ref: String!) {
  repository(owner: $owner, name: $name) {
    defaultBranchRef { name target { oid } }
    ref(qualifiedName: $ref) { name target { oid } }
  }
}"#;

fn variables(repo: &str) -> Value {
    let (owner, name) = repo.split_once('/').unwrap_or_default();
    json!({ "owner": owner, "name": name })
}

/// Commits one change to one file. `original` guards against writing over someone else's work:
/// it is what the file said when editing began, or nothing for a new file.
fn commit_file(
    c: &Client,
    location: &CodeLocation,
    message: &str,
    contents: Option<&str>,
    original: Option<&str>,
) -> Result<(), Error> {
    let repo = &location.repo.full_name;
    let mut asked = variables(repo);
    asked["ref"] = json!(format!("refs/heads/{}", location.branch));
    let found = c.graphql(HEAD, asked)?;
    let branch = if location.branch == "HEAD" {
        &found["repository"]["defaultBranchRef"]
    } else {
        &found["repository"]["ref"]
    };
    let (name, head) = (s(&branch["name"]), s(&branch["target"]["oid"]));
    if head.is_empty() {
        return Err(api_error("Files can only be changed on a branch."));
    }
    if let Some(original) = original {
        if c.file(location)?.text.as_deref() != Some(original) {
            return Err(api_error(
                "The file has changed since you opened it. Refresh and edit it again.",
            ));
        }
    }
    let changes = match contents {
        Some(text) => {
            json!({ "additions": [{ "path": location.path, "contents": base64(text.as_bytes()) }] })
        }
        None => json!({ "deletions": [{ "path": location.path }] }),
    };
    let input = json!({
        "branch": { "repositoryNameWithOwner": repo, "branchName": name },
        "expectedHeadOid": head,
        "message": { "headline": message },
        "fileChanges": changes,
    });
    c.graphql(
        "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
        json!({ "input": input }),
    )
    .map(drop)
}

impl Main {
    /// Star, watch and fork, in a repository's header.
    pub(super) fn repo_buttons(&mut self, repo: &str, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let asked = variables(repo);
        let (found, _) = self.want(&format!("me:{repo}"), cx, move |c| c.graphql(MINE, asked));
        let Some(found) = found else {
            return Vec::new();
        };
        let mine = &found["repository"];
        let starred = mine["viewerHasStarred"] == true;
        let watching = mine["viewerSubscription"] == "SUBSCRIBED";
        let mut buttons = Vec::new();
        let path = format!("/user/starred/{repo}");
        buttons.push(self.small(
            "star",
            if starred { "★ Starred" } else { "☆ Star" },
            cx,
            move |this, _, cx| {
                let path = path.clone();
                let method = if starred { "DELETE" } else { "PUT" };
                let done = if starred { "Unstarred." } else { "Starred." };
                this.act(cx, done, move |c| {
                    c.send(Request::new(method, path)).map(drop)
                });
            },
        ));
        let path = format!("/repos/{repo}/subscription");
        buttons.push(self.small(
            "watch",
            if watching { "Unwatch" } else { "Watch" },
            cx,
            move |this, _, cx| {
                let path = path.clone();
                let done = if watching {
                    "No longer watching."
                } else {
                    "Watching."
                };
                this.act(cx, done, move |c| {
                    let request = if watching {
                        Request::new("DELETE", path)
                    } else {
                        Request::new("PUT", path).body(json!({ "subscribed": true }))
                    };
                    c.send(request).map(drop)
                });
            },
        ));
        if self
            .store
            .repo_named(repo)
            .is_some_and(|r| r.private && r.via_cli)
        {
            let path = format!("/repos/{repo}");
            let (details, _) = self.want(&format!("repo:{repo}"), cx, move |c| c.get(path));
            if !details.is_some_and(|v| v["allow_forking"] == true) {
                return buttons;
            }
        }
        let (path, name) = (format!("/repos/{repo}/forks"), repo.to_string());
        buttons.push(self.small("fork", "Fork", cx, move |this, _, _| {
            let path = path.clone();
            this.confirm(
                "Fork",
                format!("Fork {name} to your account?"),
                "Fork",
                move |this, cx| {
                    let path = path.clone();
                    this.act(
                        cx,
                        "Forking. It appears in your repositories shortly.",
                        move |c| c.send(Request::new("POST", path).body(json!({}))).map(drop),
                    );
                },
            );
        }));
        buttons
    }

    pub(super) fn new_repo_button(&mut self, cx: &mut Context<Self>) -> AnyElement {
        self.small("new-repo", "New repository", cx, |this, window, cx| {
            this.ask(
                "New repository",
                "Create",
                "It is created in your account.",
                vec![
                    Ask::Line("NAME", String::new()),
                    Ask::Line("DESCRIPTION", String::new()),
                    Ask::Pick(
                        "VISIBILITY".into(),
                        vec![
                            ("private".into(), "Private".into()),
                            ("public".into(), "Public".into()),
                        ],
                        "private".into(),
                    ),
                ],
                window,
                cx,
                |this, answers, cx| {
                    let name = answers[0].clone();
                    if name.is_empty() {
                        return this.sheet_failed("Give it a name.");
                    }
                    let body = json!({
                        "name": name,
                        "description": answers[1],
                        "private": answers[2] == "private",
                        "auto_init": true,
                    });
                    this.act(cx, "Repository created.", move |c| {
                        c.send(Request::new("POST", "/user/repos").body(body))
                            .map(drop)
                    });
                },
            );
        })
    }

    /// The search and new file buttons beside a folder's path, or blame, edit and delete by a file's.
    pub(super) fn code_tools(
        &mut self,
        location: &CodeLocation,
        cx: &mut Context<Self>,
    ) -> Vec<AnyElement> {
        let mut tools = Vec::new();
        let repo = location.repo.full_name.clone();
        let can_push = self
            .store
            .repo_named(&repo)
            .unwrap_or(&location.repo)
            .can_push();
        if location.directory {
            tools.push(
                self.small("code-search", "Search code", cx, move |this, window, cx| {
                    let repo = repo.clone();
                    this.ask(
                        "Search code",
                        "Search",
                        "GitHub searches the default branch.",
                        vec![Ask::Line("SEARCH FOR", String::new())],
                        window,
                        cx,
                        move |this, answers, _| {
                            if !answers[0].is_empty() {
                                this.code_search = Some((repo.clone(), answers[0].clone()));
                                this.sheet = None;
                            }
                        },
                    );
                }),
            );
            if !can_push {
                return tools;
            }
            let folder = location.clone();
            tools.push(
                self.small("new-file", "New file", cx, move |this, window, cx| {
                    let folder = folder.clone();
                    let prefix = if folder.path.is_empty() {
                        String::new()
                    } else {
                        format!("{}/", folder.path)
                    };
                    this.ask(
                        "New file",
                        "Commit",
                        format!("It is committed straight to {}.", folder.branch),
                        vec![
                            Ask::Line("PATH", prefix),
                            Ask::Area("CONTENTS", String::new()),
                            Ask::Line("COMMIT MESSAGE", String::new()),
                        ],
                        window,
                        cx,
                        move |this, answers, cx| {
                            let path = answers[0].trim_matches('/').to_string();
                            if path.is_empty() {
                                return this.sheet_failed("Give the file a path.");
                            }
                            let file = folder.child(&path, false);
                            let message = if answers[2].is_empty() {
                                format!("Create {path}")
                            } else {
                                answers[2].clone()
                            };
                            let text = answers[1].clone();
                            this.act(cx, "Committed.", move |c| {
                                commit_file(c, &file, &message, Some(&text), None)
                            });
                        },
                    );
                }),
            );
            return tools;
        }
        let file = self
            .store
            .files
            .get(&location.key())
            .and_then(|l| l.value.clone());
        tools.push(
            self.button(
                "blame",
                Btn::new("Blame").on(self.blame),
                cx,
                |this, _, _| this.blame = !this.blame,
            )
            .into_any_element(),
        );
        if !can_push {
            return tools;
        }
        let Some(text) = file.filter(|f| !f.truncated).and_then(|f| f.text) else {
            return tools;
        };
        let (edited, original) = (location.clone(), text.clone());
        tools.push(
            self.small("edit-file", "Edit", cx, move |this, window, cx| {
                let (file, original) = (edited.clone(), original.clone());
                this.ask(
                    format!("Edit {}", file.path),
                    "Commit",
                    format!("It is committed straight to {}.", file.branch),
                    vec![
                        Ask::Area("", original.clone()),
                        Ask::Line("COMMIT MESSAGE", format!("Update {}", file.path)),
                    ],
                    window,
                    cx,
                    move |this, answers, cx| {
                        let (file, original) = (file.clone(), original.clone());
                        let (mut text, message) = (answers[0].clone(), answers[1].clone());
                        // The box gives back plain line breaks.
                        if original.contains("\r\n") && !text.contains('\r') {
                            text = text.replace('\n', "\r\n");
                        }
                        this.act(cx, "Committed.", move |c| {
                            commit_file(c, &file, &message, Some(&text), Some(&original))
                        });
                    },
                );
            }),
        );
        let (gone, original) = (location.clone(), text);
        tools.push(self.sure(
            "delete-file",
            "Delete file",
            format!("Delete {} from {}?", gone.path, gone.branch),
            "Deleted.",
            cx,
            move |c| {
                let message = format!("Delete {}", gone.path);
                commit_file(c, &gone, &message, None, Some(&original))
            },
        ));
        tools
    }

    /// Who last changed each stretch of a file.
    pub(super) fn blame_view(
        &mut self,
        location: &CodeLocation,
        text: &str,
        cx: &mut Context<Self>,
    ) -> Div {
        let t = th();
        let repo = location.repo.full_name.clone();
        let mut asked = variables(&repo);
        asked["ref"] = json!(location.branch);
        asked["path"] = json!(location.path);
        let key = format!("blame:{}", location.key());
        let (found, error) = self.want(&key, cx, move |c| c.graphql(BLAME, asked));
        let Some(found) = found else {
            return div().children(standing(&found, &error, ""));
        };
        let lines: Vec<&str> = text.lines().collect();
        let mut page = div().flex().flex_col();
        let ranges = rows(&found["repository"]["object"]["blame"]["ranges"]);
        for (index, range) in ranges.iter().enumerate() {
            let commit = &range["commit"];
            let start = range["startingLine"].as_u64().unwrap_or(1) as usize;
            let end = range["endingLine"].as_u64().unwrap_or(0) as usize;
            if start > 3000 {
                break;
            }
            let author = commit["author"]["user"]["login"]
                .as_str()
                .or_else(|| commit["author"]["name"].as_str())
                .unwrap_or("ghost");
            let (repo, sha) = (repo.clone(), s(&commit["oid"]));
            let who = self
                .pressable(("blame-range", index), cx, move |this, _, cx| {
                    this.open(Route::Commit(repo.clone(), sha.clone()), cx)
                })
                .w(px(210.))
                .flex_none()
                .pr(px(8.))
                .child(div().truncate().child(s(&commit["messageHeadline"])))
                .child(faint(format!(
                    "{author} · {}",
                    when(&commit["committedDate"])
                )));
            let code = div().flex_1().min_w_0().children(
                (start..=end.min(lines.len()))
                    .filter(|n| *n > 0)
                    .map(|number| {
                        div()
                            .flex()
                            .font_family("Menlo")
                            .text_size(px(11.5))
                            .line_height(px(17.))
                            .child(
                                div()
                                    .w(px(44.))
                                    .pr(px(10.))
                                    .text_right()
                                    .text_color(rgb(t.text_3))
                                    .child(number.to_string()),
                            )
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .child(lines[number - 1].to_string()),
                            )
                    }),
            );
            page = page.child(
                div()
                    .flex()
                    .items_start()
                    .py(px(3.))
                    .border_b_1()
                    .border_color(rgba(t.line))
                    .child(who)
                    .child(code),
            );
        }
        page
    }

    /// The results of a code search, in place of the folder.
    pub(super) fn search_results(
        &mut self,
        location: &CodeLocation,
        query: &str,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let repo = location.repo.full_name.clone();
        let path = format!(
            "/search/code?per_page=50&q={}",
            escape(&format!("{query} repo:{repo}"), "")
        );
        let (found, error) = self.want(&format!("search:{repo}:{query}"), cx, move |c| {
            c.json(Request::new("GET", path).accept("application/vnd.github.text-match+json"))
        });
        let close = self.small("search-close", "Close search", cx, |this, _, _| {
            this.code_search = None
        });
        let items = found.as_ref().map(|f| rows(&f["items"]));
        let mut card = panel().child(heading(&format!("Results for “{query}”"), vec![close]));
        card = card.children(standing(
            &items.clone().map(Value::Array),
            &error,
            "Nothing matched.",
        ));
        for (index, item) in items.unwrap_or_default().into_iter().enumerate() {
            let file = CodeLocation::root(location.repo.clone()).child(&s(&item["path"]), false);
            let fragment = s(&item["text_matches"][0]["fragment"]);
            card = card.child(
                self.pressable(("hit", index), cx, move |this, _, cx| {
                    this.open(Route::Code(Box::new(file.clone())), cx)
                })
                .py(px(4.))
                .child(
                    div()
                        .font_weight(FontWeight::SEMIBOLD)
                        .child(s(&item["path"])),
                )
                .child(
                    div()
                        .font_family("Menlo")
                        .text_size(px(11.))
                        .max_h(px(80.))
                        .overflow_hidden()
                        .child(fragment),
                ),
            );
        }
        card.into_any_element()
    }

    /// Edit, upload and delete, for one release.
    pub(super) fn release_tools(
        &mut self,
        index: usize,
        repo: &str,
        release: &Release,
        cx: &mut Context<Self>,
    ) -> Vec<AnyElement> {
        let id = release.id;
        let path = format!("/repos/{repo}/releases/{id}");
        let (name, body, pre) = (
            release.name.clone().unwrap_or_default(),
            release.body.clone().unwrap_or_default(),
            release.prerelease,
        );
        let edited = path.clone();
        let edit = self.small(
            ("release-edit", index),
            "Edit",
            cx,
            move |this, window, cx| {
                let path = edited.clone();
                let kind = if pre { "pre" } else { "full" };
                this.ask(
                    "Edit release",
                    "Save",
                    "",
                    vec![
                        Ask::Line("TITLE", name.clone()),
                        Ask::Area("NOTES", body.clone()),
                        Ask::Pick(
                            "KIND".into(),
                            vec![
                                ("full".into(), "Release".into()),
                                ("pre".into(), "Pre-release".into()),
                            ],
                            kind.into(),
                        ),
                    ],
                    window,
                    cx,
                    move |this, answers, cx| {
                        let path = path.clone();
                        let change = json!({
                            "name": answers[0],
                            "body": answers[1],
                            "prerelease": answers[2] == "pre",
                        });
                        this.act(cx, "Saved.", move |c| {
                            c.send(Request::new("PATCH", path).body(change)).map(drop)
                        });
                    },
                );
            },
        );
        let upload_to = format!("/repos/{repo}/releases/{id}/assets");
        let upload = self.small(
            ("release-upload", index),
            "Upload file",
            cx,
            move |this, _, cx| this.upload_asset(upload_to.clone(), cx),
        );
        let delete = self.sure(
            ("release-delete", index),
            "Delete release",
            format!(
                "Delete the release {}? Its tag stays. This can’t be undone.",
                release.tag_name
            ),
            "Release deleted.",
            cx,
            move |c| c.send(Request::new("DELETE", path.clone())).map(drop),
        );
        vec![edit, upload, delete]
    }

    fn upload_asset(&mut self, to: String, cx: &mut Context<Self>) {
        let picked = cx.prompt_for_paths(PathPromptOptions {
            files: true,
            directories: false,
            multiple: false,
            prompt: None,
        });
        cx.spawn(async move |this, cx| {
            let Ok(Ok(Some(paths))) = picked.await else {
                return;
            };
            let Some(file) = paths.into_iter().next() else {
                return;
            };
            let _ = this.update(cx, |this, cx| {
                let name = file
                    .file_name()
                    .map(|n| n.to_string_lossy().into_owned())
                    .unwrap_or_default();
                let path = format!("{to}?name={}", escape(&name, ""));
                this.toast("Uploading…", cx);
                this.act(cx, "Uploaded.", move |c| {
                    let data = std::fs::read(&file).map_err(|e| api_error(e.to_string()))?;
                    c.send(Request::new("POST", path).upload(data)).map(drop)
                });
            });
        })
        .detach();
    }

    pub(super) fn delete_asset(
        &mut self,
        index: usize,
        repo: &str,
        asset: &Asset,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let path = format!("/repos/{repo}/releases/assets/{}", asset.id);
        self.sure(
            ("asset-delete", index),
            "Delete",
            format!("Delete the file {}?", asset.name),
            "File deleted.",
            cx,
            move |c| c.send(Request::new("DELETE", path.clone())).map(drop),
        )
    }

    /// Whether the repository tab on show is one of those above, for a search left open elsewhere.
    pub(super) fn searching(&self, location: &CodeLocation) -> Option<String> {
        self.code_search
            .as_ref()
            .filter(|(repo, _)| {
                *repo == location.repo.full_name && self.location.repo_tab == RepoTab::Code
            })
            .map(|(_, query)| query.clone())
    }
}
