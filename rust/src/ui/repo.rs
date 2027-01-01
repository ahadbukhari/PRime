//! One repository: its code, pull requests, issues, workflow runs and releases, and one run.

use super::controls::*;
use super::conversation::markdown;
use super::theme::th;
use crate::app::state::{RepoTab, Route};
use crate::app::Main;
use crate::model::*;
use gpui_kit::component::input::Input;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::sync::Arc;

/// Lines of a file or a log drawn at most; the rest is on GitHub.
const LINES: usize = 3000;

fn bytes(size: i64) -> String {
    match size {
        ..1024 => format!("{size} B"),
        1024..1_048_576 => format!("{:.1} KB", size as f64 / 1024.),
        _ => format!("{:.1} MB", size as f64 / 1_048_576.),
    }
}

fn picture_of(data: &[u8], path: &str) -> Option<Image> {
    let format = match path.rsplit('.').next()?.to_lowercase().as_str() {
        "png" => ImageFormat::Png,
        "jpg" | "jpeg" => ImageFormat::Jpeg,
        "gif" => ImageFormat::Gif,
        "webp" => ImageFormat::Webp,
        "svg" => ImageFormat::Svg,
        "bmp" => ImageFormat::Bmp,
        "tiff" => ImageFormat::Tiff,
        _ => return None,
    };
    Some(Image::from_bytes(format, data.to_vec()))
}

fn step_color(status: &str, conclusion: Option<&str>) -> u32 {
    run_color(RunState::of(status, conclusion))
}

fn mono() -> Div {
    div()
        .font_family("Menlo")
        .text_size(px(11.5))
        .line_height(px(17.))
}

impl Main {
    pub(super) fn repo_page(
        &mut self,
        name: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let repo = self.store.repo_or_stub(name);
        let tab = self.location.repo_tab;
        let tabs: Vec<(RepoTab, &str)> = RepoTab::ALL.iter().map(|t| (*t, t.title())).collect();
        let counts = self.store.open_counts(name);
        let tabs = self.counted_segments(
            "repo-tabs",
            &tabs,
            tab,
            |tab| match tab {
                RepoTab::PullRequests => counts.map(|(prs, _)| prs),
                RepoTab::Issues => counts.map(|(_, issues)| issues),
                _ => None,
            },
            cx,
            |this, tab, _, cx| {
                let mut location = this.location.clone();
                location.repo_tab = tab;
                this.go(location, cx);
            },
        );
        let url = repo.url.clone();
        let open = self.button(
            "repo-open",
            Btn::square("open", "Open on GitHub"),
            cx,
            move |_, _, cx| cx.open_url(&url),
        );
        let invited = name.to_string();
        let invite = self.button(
            "repo-invite",
            Btn::new("Add Collaborator").icon("user"),
            cx,
            move |this, window, cx| this.open_collaborator(invited.clone(), window, cx),
        );
        let header = div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(8.))
            .p(px(14.))
            .border_b_1()
            .border_color(rgba(t.line))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(icon("repo", 16., t.text_3))
                    .child(div().flex_1().min_w_0().child(title(name)))
                    .when(repo.private, |d| d.child(chip("Private", None)))
                    .when(repo.archived, |d| d.child(chip("Archived", Some(t.amber))))
                    .when(repo.via_cli, |d| {
                        d.child(chip(format!("GitHub CLI · {}", repo.role()), Some(t.blue)))
                    })
                    .children(self.repo_buttons(name, cx))
                    .when(
                        repo.viewer_permission.as_deref() == Some("ADMIN") && !repo.archived,
                        |d| d.child(invite),
                    )
                    .child(open),
            )
            .when(!repo.description.is_empty(), |d| {
                d.child(muted(repo.description.clone()).truncate())
            })
            .child(faint(
                [
                    repo.language.clone(),
                    Some(format!("★ {}", repo.stars)),
                    Some(format!("{} forks", repo.forks)),
                    (!repo.private).then(|| "Public".to_string()),
                ]
                .into_iter()
                .flatten()
                .collect::<Vec<_>>()
                .join(" · "),
            ))
            .child(
                div()
                    .id("repo-tabs-row")
                    .flex()
                    .overflow_x_scroll()
                    .child(tabs),
            );
        let body = match tab {
            RepoTab::Code => {
                let mut location = CodeLocation::root(repo);
                if let Some(branch) = self.store.picked_branch.get(name) {
                    location.branch = branch.clone();
                }
                self.code_view(&location, cx)
            }
            RepoTab::PullRequests | RepoTab::Issues => {
                self.repo_items(name, tab == RepoTab::Issues, window, cx)
            }
            RepoTab::Commits => self.history_tab(name, cx),
            RepoTab::Actions => self.actions_tab(name, cx),
            RepoTab::Releases => self.releases_tab(name, cx),
            RepoTab::Discussions => self.discussions_tab(name, cx),
            RepoTab::Security => self.security_tab(name, cx),
            RepoTab::Branches => self.branches_tab(name, cx),
            RepoTab::Settings => self.settings_tab(name, cx),
        };
        card()
            .flex_1()
            .min_w_0()
            .overflow_hidden()
            .child(header)
            .child(
                div()
                    .id(SharedString::from(format!("repo-body:{name}:{tab:?}")))
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .gap(px(10.))
                    .p(px(14.))
                    .overflow_y_scroll()
                    .child(body),
            )
            .into_any_element()
    }

    // Code

    pub(super) fn branch_picker(&mut self, location: &CodeLocation, cx: &mut Context<Self>) -> Div {
        let name = location.repo.full_name.clone();
        let branches: Vec<String> = self
            .store
            .repo
            .get(&name)
            .and_then(|r| r.branches.value.as_ref())
            .map(|b| b.iter().map(|b| b.name.clone()).collect())
            .unwrap_or_default();
        let rows: Vec<AnyElement> = if branches.is_empty() {
            vec![muted("Loading branches…").p(px(8.)).into_any_element()]
        } else {
            branches
                .into_iter()
                .take(200)
                .enumerate()
                .map(|(index, branch)| {
                    let on = branch == location.branch;
                    let (repo, chosen, from) = (name.clone(), branch.clone(), location.clone());
                    self.menu_row(("branch", index), on, branch, cx, move |this, _, cx| {
                        this.store
                            .picked_branch
                            .insert(repo.clone(), chosen.clone());
                        let mut to = from.clone();
                        to.branch = chosen.clone();
                        // A file or folder opened on top is swapped for the same one on the new branch.
                        if let Some(Route::Code(top)) = this.location.path.last_mut() {
                            **top = to.clone();
                        }
                        this.load_code(&to, false, cx);
                        this.load_repo_tab(&repo, false, cx);
                        this.save_workspace();
                    })
                })
                .collect()
        };
        let text = if location.branch == "HEAD" {
            "Default branch".to_string()
        } else {
            location.branch.clone()
        };
        let repo = name.clone();
        div()
            .flex_none()
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(move |this, _, _, cx| this.load_branches(&repo, cx)),
            )
            .child(self.drop_down("branches", Btn::new(text).icon("commit"), rows, cx))
    }

    fn crumbs(&mut self, location: &CodeLocation, cx: &mut Context<Self>) -> Div {
        let t = th();
        let mut row = div()
            .flex()
            .flex_1()
            .min_w_0()
            .flex_wrap()
            .items_center()
            .gap(px(4.));
        let mut trail = vec![(location.repo.name().to_string(), location.child("", true))];
        let mut walked = String::new();
        for part in location.path.split('/').filter(|p| !p.is_empty()) {
            if !walked.is_empty() {
                walked.push('/');
            }
            walked.push_str(part);
            let directory = walked != location.path || location.directory;
            trail.push((part.to_string(), location.child(&walked, directory)));
        }
        let last = trail.len() - 1;
        for (index, (text, to)) in trail.into_iter().enumerate() {
            if index > 0 {
                row = row.child(faint("/"));
            }
            if index == last {
                row = row.child(div().font_weight(FontWeight::SEMIBOLD).child(text));
            } else {
                row = row.child(
                    self.pressable(("crumb", index), cx, move |this, _, cx| {
                        this.open(Route::Code(Box::new(to.clone())), cx)
                    })
                    .text_color(rgb(t.accent_text))
                    .child(text),
                );
            }
        }
        row
    }

    /// A folder with its README, or a file.
    pub(super) fn code_view(
        &mut self,
        location: &CodeLocation,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let picker = self.branch_picker(location, cx);
        let crumbs = self.crumbs(location, cx);
        let url = location.web_url();
        let web = self.button(
            "code-web",
            Btn::square("open", "Open on GitHub"),
            cx,
            move |_, _, cx| cx.open_url(&url),
        );
        let bar = div()
            .flex()
            .flex_none()
            .items_center()
            .gap(px(10.))
            .child(picker)
            .child(crumbs)
            .children(self.code_tools(location, cx))
            .child(web);
        let body = if let Some(query) = self.searching(location).filter(|_| location.directory) {
            self.search_results(location, &query, cx)
        } else if location.directory {
            self.folder_view(location, cx)
        } else {
            self.file_view(location, cx)
        };
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .child(bar)
            .child(body)
            .into_any_element()
    }

    fn folder_view(&mut self, location: &CodeLocation, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let load = self.store.listings.get(&location.key());
        let error = load.and_then(|l| l.error.clone());
        let Some(listing) = load.and_then(|l| l.value.clone()) else {
            return match error {
                Some(error) => problem(&error).into_any_element(),
                None => busy().into_any_element(),
            };
        };
        let mut table = card().flex_none().py(px(4.));
        if let Some(latest) = &listing.latest {
            table = table.child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .px(px(12.))
                    .py(px(5.))
                    .border_b_1()
                    .border_color(rgba(t.line))
                    .child(
                        div()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(latest.author.clone()),
                    )
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .truncate()
                            .child(latest.headline.clone()),
                    )
                    .child(faint(format!(
                        "{} · {} · {} commits",
                        latest.oid.chars().take(7).collect::<String>(),
                        ago(latest.date),
                        listing.commit_count
                    ))),
            );
        }
        if !location.path.is_empty() {
            let to = location.parent();
            table = table.child(
                self.pressable("up", cx, move |this, _, cx| {
                    this.open(Route::Code(Box::new(to.clone())), cx)
                })
                .px(px(12.))
                .py(px(4.))
                .hover(|d| d.bg(rgba(t.raise_2)))
                .child(".."),
            );
        }
        for (index, entry) in listing.entries.iter().enumerate() {
            let commit = listing.commits.get(&entry.path);
            let (kind, path) = (entry.kind, entry.path.clone());
            let from = location.clone();
            table = table.child(
                self.pressable(("entry", index), cx, move |this, _, cx| match kind {
                    EntryKind::Submodule => cx.open_url(&from.web_url()),
                    _ => this.open(
                        Route::Code(Box::new(from.child(&path, kind == EntryKind::Folder))),
                        cx,
                    ),
                })
                .flex()
                .items_center()
                .gap(px(9.))
                .px(px(12.))
                .py(px(4.))
                .hover(|d| d.bg(rgba(t.raise_2)))
                .child(icon(
                    if kind == EntryKind::Folder {
                        "folder"
                    } else {
                        "file"
                    },
                    14.,
                    if kind == EntryKind::Folder {
                        t.blue
                    } else {
                        t.text_3
                    },
                ))
                .child(
                    div()
                        .w(px(240.))
                        .flex_none()
                        .truncate()
                        .child(entry.name.clone()),
                )
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .truncate()
                        .text_color(rgb(t.text_3))
                        .child(commit.map(|c| c.headline.clone()).unwrap_or_default()),
                )
                .child(faint(commit.map(|c| ago(c.date)).unwrap_or_default())),
            );
        }
        let readme = listing.readme.as_ref().map(|text| {
            let name = listing
                .readme_entry()
                .map_or("README", |e| e.name.as_str())
                .to_string();
            let body = if is_markdown(&name) {
                markdown(
                    SharedString::from(format!("readme-{}", location.key())),
                    text,
                )
                .into_any_element()
            } else {
                mono().child(text.clone()).into_any_element()
            };
            panel()
                .child(div().font_weight(FontWeight::SEMIBOLD).child(name))
                .child(body)
        });
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .children(error.map(|e| problem(&e)))
            .child(table)
            .children(readme)
            .into_any_element()
    }

    fn file_view(&mut self, location: &CodeLocation, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let key = location.key();
        let load = self.store.files.get(&key);
        let error = load.and_then(|l| l.error.clone());
        let Some(file) = load.and_then(|l| l.value.clone()) else {
            return match error {
                Some(error) => problem(&error).into_any_element(),
                None => busy().into_any_element(),
            };
        };
        let copy = file.text.clone().map(|text| {
            self.button(
                "copy-file",
                Btn::square("copy", "Copy contents"),
                cx,
                move |this, _, cx| {
                    cx.write_to_clipboard(ClipboardItem::new_string(text.clone()));
                    this.toast("Copied.", cx);
                },
            )
        });
        let preview = (is_markdown(&location.path) && !self.blame).then(|| {
            self.segments(
                "file-mode",
                &[(true, "Preview"), (false, "Code")],
                !self.source_shown,
                cx,
                |this, preview, _, _| {
                    this.source_shown = !preview;
                },
            )
        });
        let bar = div()
            .flex()
            .items_center()
            .gap(px(8.))
            .child(faint(bytes(file.size)))
            .child(div().flex_1())
            .children(preview)
            .children(copy);
        let shown: AnyElement =
            if let Some(data) = file
                .image
                .as_ref()
                .and_then(|d| picture_of(d, &location.path))
            {
                div()
                    .flex()
                    .justify_center()
                    .child(img(Arc::new(data)).max_w_full().max_h(px(600.)))
                    .into_any_element()
            } else if let Some(text) = &file.text {
                if is_markdown(&location.path) && !self.source_shown {
                    markdown(SharedString::from(format!("file-{key}")), text).into_any_element()
                } else {
                    let language = crate::syntax::language(&location.path);
                    let mut open = None;
                    let lines: Vec<AnyElement> =
                        text.lines()
                            .take(LINES)
                            .enumerate()
                            .map(|(number, line)| {
                                let colors = language
                                    .as_ref()
                                    .map(|l| crate::syntax::scan(line, l, &mut open))
                                    .unwrap_or_default();
                                mono()
                                    .flex()
                                    .items_start()
                                    .child(
                                        div()
                                            .flex_none()
                                            .w(px(44.))
                                            .pr(px(12.))
                                            .text_right()
                                            .text_color(rgb(t.text_3))
                                            .child((number + 1).to_string()),
                                    )
                                    .child(div().flex_1().min_w_0().child(
                                        super::diffview::code_text(line, &colors, &[], t.green),
                                    ))
                                    .into_any_element()
                            })
                            .collect();
                    let cut = text.lines().count() > LINES || file.truncated;
                    div()
                        .flex()
                        .flex_col()
                        .children(lines)
                        .when(cut, |d| {
                            d.child(muted("The rest of this file is on GitHub.").pt(px(8.)))
                        })
                        .into_any_element()
                }
            } else {
                muted("This file can’t be shown here. Open it on GitHub.").into_any_element()
            };
        let body = match &file.text {
            Some(text) if self.blame => self.blame_view(location, text, cx).into_any_element(),
            _ => shown,
        };
        panel().child(bar).child(body).into_any_element()
    }

    // Pull requests and issues

    fn repo_items(
        &mut self,
        name: &str,
        issues: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let source = (name.to_string(), issues);
        let choice = self.repo_lists.get(&source).cloned().unwrap_or_default();
        if self.fields.filter_source.as_ref() != Some(&source) {
            self.fields.filter_source = Some(source);
            for (field, value) in [
                (&self.fields.author, &choice.filters.author),
                (&self.fields.assignee, &choice.filters.assignee),
                (&self.fields.label, &choice.filters.label),
            ] {
                super::set_text(field, value, window, cx);
            }
        }
        let states: Vec<(PrState, &str)> = if issues {
            vec![(PrState::Open, "Open"), (PrState::Closed, "Closed")]
        } else {
            PrState::ALL.iter().map(|s| (*s, s.title())).collect()
        };
        let repo = name.to_string();
        let state = self.segments(
            "repo-state",
            &states,
            choice.state,
            cx,
            move |this, state, _, cx| {
                this.repo_lists
                    .entry((repo.clone(), issues))
                    .or_default()
                    .state = state;
                this.load_repo_tab(&repo, false, cx);
            },
        );
        let repo = name.to_string();
        let apply = self.button(
            "apply-filters",
            Btn::new("Filter"),
            cx,
            move |this, _, cx| {
                let read = |field: &Entity<gpui_kit::component::input::InputState>, cx: &App| {
                    field.read(cx).value().trim().to_string()
                };
                let filters = crate::app::state::ItemFilters {
                    author: read(&this.fields.author, cx),
                    assignee: read(&this.fields.assignee, cx),
                    label: read(&this.fields.label, cx),
                };
                this.repo_lists
                    .entry((repo.clone(), issues))
                    .or_default()
                    .filters = filters;
                this.load_repo_tab(&repo, false, cx);
            },
        );
        let repo = name.to_string();
        let clear = (!choice.filters.is_empty()).then(|| {
            self.button(
                "clear-filters",
                Btn::square("close", "Clear filters"),
                cx,
                move |this, window, cx| {
                    this.repo_lists
                        .entry((repo.clone(), issues))
                        .or_default()
                        .filters = Default::default();
                    for field in [
                        &this.fields.author,
                        &this.fields.assignee,
                        &this.fields.label,
                    ] {
                        super::set_text(field, "", window, cx);
                    }
                    this.load_repo_tab(&repo, false, cx);
                },
            )
        });
        let repo = name.to_string();
        let new = if issues {
            self.button(
                "new-issue",
                Btn::new("New Issue").icon("plus").primary(),
                cx,
                move |this, window, cx| this.open_new_issue(repo.clone(), window, cx),
            )
        } else {
            self.button(
                "repo-new-pr",
                Btn::new("New Pull Request").icon("plus").primary(),
                cx,
                move |this, window, cx| this.open_new_pull_request(Some(repo.clone()), window, cx),
            )
        };
        let field = |state: &Entity<gpui_kit::component::input::InputState>| {
            div().w(px(130.)).child(Input::new(state))
        };
        let bar = div()
            .flex()
            .flex_wrap()
            .items_center()
            .gap(px(8.))
            .child(state)
            .child(field(&self.fields.author))
            .child(field(&self.fields.assignee))
            .child(field(&self.fields.label))
            .child(apply)
            .children(clear)
            .child(div().flex_1())
            .when(
                self.store.repo_named(name).is_none_or(|repo| {
                    if issues {
                        repo.can_open_issue()
                    } else {
                        repo.can_push()
                    }
                }),
                |d| d.child(new),
            );

        let key = self.repo_list_key(name, issues);
        let (pages, loading, error) = match &key {
            Some(key) => {
                let load = self.store.history.get(key);
                (
                    load.and_then(|l| l.value.clone()),
                    load.is_some_and(|l| l.loading),
                    load.and_then(|l| l.error.clone()),
                )
            }
            None => {
                let load = self.store.repo.get(name).map(|r| &r.items);
                let value = load.and_then(|l| l.value.as_ref()).map(|v| {
                    if issues {
                        v.1.clone()
                    } else {
                        v.0.clone()
                    }
                });
                (
                    value,
                    load.is_some_and(|l| l.loading),
                    load.and_then(|l| l.error.clone()),
                )
            }
        };
        let mut table = card().flex_none().py(px(4.));
        let more = pages.as_ref().is_some_and(|p| p.has_more);
        let noun = if issues { "issues" } else { "pull requests" };
        let summary = pages.as_ref().map(|pages| {
            let loaded = pages.items.len();
            let total = pages.total.max(loaded as i64);
            let amount = if total > loaded as i64 {
                format!("{loaded} of {total}")
            } else {
                total.to_string()
            };
            let label = if choice.filters.is_empty() {
                "Results"
            } else {
                "Matching results"
            };
            faint(format!("{label} · {amount}"))
        });
        match pages {
            Some(pages) if pages.items.is_empty() => {
                let message = if !choice.filters.is_empty() {
                    format!("No {noun} match these filters.")
                } else if choice.state == PrState::All {
                    format!("No {noun}.")
                } else {
                    format!("No {} {noun}.", choice.state.title().to_lowercase())
                };
                table = table.child(muted(message).p(px(12.)))
            }
            Some(pages) => {
                for (index, item) in pages.items.into_iter().enumerate() {
                    table = table.child(self.item_row(("repo-item", index), item, cx, true));
                }
            }
            None if loading => table = table.child(busy()),
            None => table = table.child(muted("Not loaded.").p(px(12.))),
        }
        if more {
            let repo = name.to_string();
            table = table.child(self.load_more_row(
                "repo-more",
                cx,
                move |this, _, cx| match &key {
                    Some(key) => this.load_older(key.clone(), cx),
                    None => {
                        let data = this.store.repo.entry(repo.clone()).or_default();
                        let pages = if issues {
                            &mut data.issue_pages
                        } else {
                            &mut data.pr_pages
                        };
                        *pages = (*pages).max(1) + 1;
                        this.load_repo_tab(&repo, true, cx);
                    }
                },
                loading,
            ));
        }
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .child(bar)
            .children(summary)
            .children(error.map(|e| problem(&e)))
            .child(table)
            .into_any_element()
    }

    // Actions

    fn actions_tab(&mut self, name: &str, cx: &mut Context<Self>) -> AnyElement {
        let section = self.actions_section;
        let sections = self.segments(
            "actions-section",
            &[
                (0u8, "Runs"),
                (1, "Secrets"),
                (2, "Variables"),
                (3, "Caches"),
            ],
            section,
            cx,
            |this, section, _, _| this.actions_section = section,
        );
        let sections = div().flex().child(sections);
        if section != 0 {
            return div()
                .flex()
                .flex_col()
                .flex_none()
                .gap(px(10.))
                .child(sections)
                .child(self.actions_admin(name, section, cx))
                .into_any_element();
        }
        let t = th();
        let data = self.store.repo.get(name);
        let workflows: Vec<Workflow> = data
            .and_then(|d| d.workflows.value.clone())
            .unwrap_or_default();
        let runs = data.and_then(|d| d.runs.value.clone());
        let loading = data.is_some_and(|d| d.runs.loading);
        let error = data.and_then(|d| d.runs.error.clone().or_else(|| d.workflows.error.clone()));

        let failed = self.runs_failed_only;
        let failed_button = self.button(
            "failed-only",
            Btn::new("Failed only").on(failed),
            cx,
            |this, _, _| {
                this.runs_failed_only = !this.runs_failed_only;
            },
        );
        let chosen = self
            .runs_workflow
            .and_then(|id| workflows.iter().find(|w| w.id == id));
        let chosen_name = chosen.map_or("All workflows".to_string(), |w| w.name.clone());
        let chosen_id = chosen.map(|w| w.id);
        let mut rows = vec![self.menu_row(
            "all-workflows",
            chosen_id.is_none(),
            "All workflows",
            cx,
            |this, _, _| this.runs_workflow = None,
        )];
        for (index, workflow) in workflows.iter().enumerate() {
            let id = workflow.id;
            rows.push(self.menu_row(
                ("workflow", index),
                chosen_id == Some(id),
                workflow.name.clone(),
                cx,
                move |this, _, _| this.runs_workflow = Some(id),
            ));
        }
        let filter = self.drop_down(
            "workflow-filter",
            Btn::new(chosen_name).icon("bolt"),
            rows,
            cx,
        );

        let branch = self
            .store
            .repo_or_stub(name)
            .default_branch
            .unwrap_or_else(|| "HEAD".into());
        let run_rows: Vec<AnyElement> = workflows
            .iter()
            .enumerate()
            .filter(|(_, w)| w.state == "active")
            .map(|(index, workflow)| {
                let (repo, workflow) = (name.to_string(), workflow.clone());
                if self.demo && workflow.id == 2 {
                    return muted("Release · Automatic only")
                        .p(px(7.))
                        .into_any_element();
                }
                if self.menu == Some("run-workflow") && !self.demo {
                    let (r, p, b) = (repo.clone(), workflow.path.clone(), branch.clone());
                    let key = format!("manual:{r}:{b}:{p}");
                    // Bound concurrent reads on repositories with many workflows.
                    if self
                        .store
                        .data
                        .iter()
                        .filter(|(k, v)| k.starts_with("manual:") && v.loading)
                        .count()
                        >= 4
                        && self.store.data.get(&key).is_none_or(|v| v.value.is_none())
                    {
                        return muted(format!("{} · Checking…", workflow.name))
                            .p(px(7.))
                            .into_any_element();
                    }
                    let (manual, error) = self.want(&key, cx, move |c| {
                        Ok(serde_json::json!(crate::dispatch::inputs(
                            &c.workflow_source(&p, &r, &b)?
                        )
                        .is_some()))
                    });
                    if manual == Some(false.into()) || manual.is_none() && error.is_none() {
                        return muted(format!(
                            "{} · {}",
                            workflow.name,
                            if manual.is_none() {
                                "Checking…"
                            } else {
                                "Automatic only"
                            }
                        ))
                        .p(px(7.))
                        .into_any_element();
                    }
                }
                self.menu_row(
                    ("dispatch", index),
                    false,
                    workflow.name.clone(),
                    cx,
                    move |this, window, cx| {
                        this.open_dispatch(repo.clone(), workflow.clone(), window, cx)
                    },
                )
            })
            .collect();
        let dispatch = (self.store.can_push(name) && !run_rows.is_empty()).then(|| {
            self.drop_down(
                "run-workflow",
                Btn::new("Run workflow").icon("play"),
                run_rows,
                cx,
            )
        });
        let bar = div()
            .flex()
            .items_center()
            .gap(px(8.))
            .child(filter)
            .child(failed_button)
            .child(div().flex_1())
            .children(dispatch);

        let mut table = card().flex_none().py(px(4.));
        match runs {
            Some(runs) => {
                let shown: Vec<Run> = runs
                    .into_iter()
                    .filter(|r| !failed || r.state() == RunState::Failure)
                    .filter(|r| chosen_id.is_none_or(|id| r.workflow_id == Some(id)))
                    .collect();
                if shown.is_empty() {
                    table = table.child(muted("No workflow runs.").p(px(12.)));
                }
                for (index, run) in shown.into_iter().enumerate() {
                    table = table.child(self.run_row(("repo-run", index), run, cx, true));
                }
            }
            None if loading => table = table.child(busy()),
            None => table = table.child(muted("Not loaded.").text_color(rgb(t.text_3)).p(px(12.))),
        }
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .child(sections)
            .child(bar)
            .children(error.map(|e| problem(&e)))
            .child(table)
            .into_any_element()
    }

    // Releases

    fn releases_tab(&mut self, name: &str, cx: &mut Context<Self>) -> AnyElement {
        let can_push = self.store.can_push(name);
        let t = th();
        let load = self.store.repo.get(name).map(|r| &r.releases);
        let builds: Vec<Run> = self
            .store
            .repo
            .get(name)
            .and_then(|r| r.builds.value.clone().or_else(|| r.runs.value.clone()))
            .unwrap_or_default()
            .into_iter()
            .filter(|r| r.event == "release")
            .collect();
        let releases = load.and_then(|l| l.value.clone());
        let error = load.and_then(|l| l.error.clone());
        let repo = name.to_string();
        let mut history = Vec::new();
        for (index, run) in builds.iter().cloned().enumerate() {
            let label = format!(
                "{} · #{} · {}",
                run.head_branch.as_deref().unwrap_or("Release"),
                run.run_number,
                run.state().label()
            );
            history.push(self.menu_row(
                ("build-history", index),
                false,
                label,
                cx,
                move |this, _, cx| this.open(Route::Run(Box::new(run.clone())), cx),
            ));
        }
        let builds_error = self
            .store
            .repo
            .get(name)
            .and_then(|r| r.builds.error.clone());
        let history = self.drop_down(
            "release-history",
            Btn::new(format!("Release builds ({})", history.len())).enabled(!history.is_empty()),
            history,
            cx,
        );
        let new = self.button(
            "new-release",
            Btn::new("Draft a new release").icon("plus").primary(),
            cx,
            move |this, window, cx| this.open_new_release(repo.clone(), window, cx),
        );
        let mut list = div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(10.))
            .child(
                div()
                    .flex()
                    .gap(px(8.))
                    .justify_end()
                    .child(history)
                    .when(can_push, |d| d.child(new)),
            )
            .children(builds_error.map(|e| problem(&e)));
        list = list.children(error.clone().map(|e| problem(&e)));
        let Some(releases) = releases else {
            return list
                .when(error.is_none(), |d| d.child(busy()))
                .into_any_element();
        };
        if releases.is_empty() {
            return list.child(muted("No releases yet.")).into_any_element();
        }
        for (index, release) in releases.into_iter().enumerate() {
            let url = release.html_url.clone();
            let open = self.button(
                ("release-open", index),
                Btn::square("open", "Open on GitHub"),
                cx,
                move |_, _, cx| cx.open_url(&url),
            );
            let publish = (can_push && release.draft).then(|| {
                let (repo, id, tag) = (name.to_string(), release.id, release.tag_name.clone());
                self.button(
                    ("publish", index),
                    Btn::new("Publish…"),
                    cx,
                    move |this, _, _| {
                        let (repo, reload) = (repo.clone(), repo.clone());
                        this.confirm(
                            "Publish release",
                            format!(
                                "Publish {tag}? Everyone who can see the repository will see it."
                            ),
                            "Publish",
                            move |this, cx| {
                                let (repo, reload) = (repo.clone(), reload.clone());
                                this.write(
                                    cx,
                                    "Release published.",
                                    move |c| c.publish_release(id, &repo).map(drop),
                                    move |this, cx| this.load_repo_tab(&reload, true, cx),
                                );
                            },
                        );
                    },
                )
            });
            let by = release
                .author
                .as_ref()
                .map(|a| format!("{} · ", a.login))
                .unwrap_or_default();
            let build = builds
                .iter()
                .filter(|r| !release.draft && r.head_branch.as_deref() == Some(&release.tag_name))
                .max_by_key(|r| (r.created_at, r.updated_at))
                .map(|run| {
                    let state = run.state();
                    let text = match state {
                        RunState::Success => "Build succeeded",
                        RunState::Failure => "Build failed",
                        RunState::Running => "Building…",
                        RunState::Queued => "Build queued",
                        RunState::Cancelled => "Build cancelled",
                        _ => "Build finished",
                    };
                    let run = run.clone();
                    self.pressable(("release-build", index), cx, move |this, _, cx| {
                        this.open(Route::Run(Box::new(run.clone())), cx)
                    })
                    .child(chip(text, Some(run_color(state))))
                });
            let mut entry = panel().child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(icon("tag", 15., t.text_3))
                    .child(
                        div()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(release.title().to_string()),
                    )
                    .child(chip(release.tag_name.clone(), None))
                    .when(release.draft, |d| d.child(chip("Draft", Some(t.amber))))
                    .when(release.prerelease, |d| {
                        d.child(chip("Pre-release", Some(t.blue)))
                    })
                    .children(build)
                    .child(div().flex_1())
                    .child(faint(format!(
                        "{by}{}",
                        ago(release.published_at.or(Some(release.created_at)))
                    )))
                    .children(publish)
                    .when(can_push, |d| {
                        d.children(self.release_tools(index, name, &release, cx))
                    })
                    .child(open),
            );
            if let Some(body) = release.body.as_deref().filter(|b| !b.is_empty()) {
                entry = entry.child(markdown(("release-body", index), body));
            }
            for (asset_index, asset) in release.assets.iter().enumerate() {
                let url = asset.browser_download_url.clone();
                entry = entry.child(
                    self.pressable(
                        ("asset", index * 1000 + asset_index),
                        cx,
                        move |_, _, cx| cx.open_url(&url),
                    )
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(icon("download", 13., t.text_3))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .truncate()
                            .child(asset.name.clone()),
                    )
                    .child(faint(format!(
                        "{} · {} downloads",
                        bytes(asset.size),
                        asset.download_count
                    )))
                    .when(can_push, |d| {
                        d.child(self.delete_asset(index * 1000 + asset_index, name, asset, cx))
                    }),
                );
            }
            list = list.child(entry);
        }
        list.into_any_element()
    }

    // One run

    pub(super) fn run_page(&mut self, listed: &Run, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let data = self.store.run_data.get(&listed.id);
        let run = data
            .and_then(|d| d.run.clone())
            .unwrap_or_else(|| listed.clone());
        let jobs = data.and_then(|d| d.jobs.value.clone());
        let jobs_error = data.and_then(|d| d.jobs.error.clone());
        let artifacts = data
            .and_then(|d| d.artifacts.value.clone())
            .unwrap_or_default();
        let artifacts_error = data.and_then(|d| d.artifacts.error.clone());
        let open_job = data.and_then(|d| d.open_job);
        let log = open_job.and_then(|j| data?.logs.get(&j).cloned());

        let state = run.state();
        let repo = run.repo().to_string();
        let url = run.html_url.clone();
        let open = self.button(
            "run-open",
            Btn::square("open", "Open on GitHub"),
            cx,
            move |_, _, cx| cx.open_url(&url),
        );
        let mut actions = div().flex().flex_wrap().gap(px(8.));
        let asked = run.clone();
        let again = move |this: &mut Main, cx: &mut Context<Main>, run: &Run| {
            this.load_run(run, true, cx);
            this.refresh(false, cx);
        };
        let can_push = self.store.can_push(&repo);
        if can_push && state.active() {
            let run = asked.clone();
            actions = actions.child(
                self.button(
                    "cancel-run",
                    Btn::new("Cancel run")
                        .icon("stop")
                        .danger()
                        .busy(self.writing),
                    cx,
                    move |this, _, _| {
                        let run = run.clone();
                        this.confirm(
                            "Cancel run",
                            format!("Cancel {} #{}?", run.workflow(), run.run_number),
                            "Cancel run",
                            move |this, cx| {
                                let (asked, after) = (run.clone(), run.clone());
                                this.write(
                                    cx,
                                    "Cancelling.",
                                    move |c| c.cancel(asked.id, asked.repo()),
                                    move |this, cx| again(this, cx, &after),
                                );
                            },
                        );
                    },
                ),
            );
        } else if can_push {
            for (name, text, failed_only) in [
                ("rerun-all", "Re-run all jobs", false),
                ("rerun-failed", "Re-run failed jobs", true),
            ] {
                if failed_only && state != RunState::Failure {
                    continue;
                }
                let run = asked.clone();
                actions = actions.child(self.button(
                    name,
                    Btn::new(text).icon("restart").busy(self.writing),
                    cx,
                    move |this, _, cx| {
                        let (asked, after) = (run.clone(), run.clone());
                        this.write(
                            cx,
                            "Re-run requested.",
                            move |c| c.rerun(asked.id, asked.repo(), failed_only),
                            move |this, cx| again(this, cx, &after),
                        );
                    },
                ));
            }
        }
        let name = repo.clone();
        let repo_link = self
            .pressable("run-repo", cx, move |this, _, cx| {
                this.open_repo(&name, RepoTab::Actions, cx)
            })
            .text_color(rgb(t.accent_text))
            .child(repo.clone());
        let header = panel()
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(dot(run_color(state)))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .font_family("Inter Display")
                            .text_size(px(17.))
                            .child(run.display_title.clone()),
                    )
                    .child(chip(state.label(), Some(run_color(state))))
                    .child(open),
            )
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.))
                    .child(repo_link)
                    .child(faint(format!(
                        "{} #{}{} · {} · {} · {} · {}",
                        run.workflow(),
                        run.run_number,
                        run.run_attempt
                            .filter(|a| *a > 1)
                            .map(|a| format!(" (attempt {a})"))
                            .unwrap_or_default(),
                        run.event,
                        run.head_branch.as_deref().unwrap_or(""),
                        run.head_sha.chars().take(7).collect::<String>(),
                        run.actor.as_ref().map_or("", |a| &a.login),
                    )))
                    .child(faint(elapsed(
                        run.run_started_at,
                        (!state.active()).then_some(run.updated_at),
                    ))),
            )
            .child(actions);

        let mut jobs_card = panel().child(div().font_weight(FontWeight::SEMIBOLD).child("Jobs"));
        match jobs {
            None => {
                jobs_card = jobs_card.child(match &jobs_error {
                    Some(error) => problem(error),
                    None => busy(),
                })
            }
            Some(jobs) => {
                for (index, job) in jobs.into_iter().enumerate() {
                    let opened = open_job == Some(job.id);
                    let (run_for, job_id) = (run.clone(), job.id);
                    let rerun = (can_push && !state.active()).then(|| {
                        let run = run.clone();
                        self.button(
                            ("rerun-job", index),
                            Btn::square("restart", "Re-run this job"),
                            cx,
                            move |this, _, cx| {
                                let (repo, after) = (run.repo().to_string(), run.clone());
                                this.write(
                                    cx,
                                    "Re-run requested.",
                                    move |c| c.rerun_job(job_id, &repo),
                                    move |this, cx| again(this, cx, &after),
                                );
                            },
                        )
                    });
                    jobs_card = jobs_card.child(
                        self.pressable(("job", index), cx, move |this, _, cx| {
                            this.toggle_job(&run_for, job_id, cx)
                        })
                        .flex()
                        .items_center()
                        .gap(px(8.))
                        .child(icon(
                            if opened { "chevron" } else { "right" },
                            11.,
                            t.text_3,
                        ))
                        .child(dot(step_color(&job.status, job.conclusion.as_deref())))
                        .child(div().flex_1().min_w_0().truncate().child(job.name.clone()))
                        .child(faint(elapsed(job.started_at, job.completed_at)))
                        .children(rerun),
                    );
                    if !opened {
                        continue;
                    }
                    for step in &job.steps {
                        jobs_card = jobs_card.child(
                            div()
                                .flex()
                                .items_center()
                                .gap(px(8.))
                                .pl(px(28.))
                                .child(dot(step_color(&step.status, step.conclusion.as_deref())))
                                .child(div().flex_1().min_w_0().truncate().child(step.name.clone()))
                                .child(faint(elapsed(step.started_at, step.completed_at))),
                        );
                    }
                    let Some(log) = &log else { continue };
                    jobs_card = jobs_card.child(match (&log.value, &log.error) {
                        (Some(output), _) => {
                            let text = &output.tail;
                            let lines: Vec<&str> = text.lines().collect();
                            let start = lines.len().saturating_sub(400);
                            let active = job.status != "completed" && run.state().active();
                            let shown = if active {
                                lines[start..]
                                    .iter()
                                    .rev()
                                    .copied()
                                    .collect::<Vec<_>>()
                                    .join("\n")
                            } else {
                                lines[start..].join("\n")
                            };
                            let start = start + output.earlier;
                            let failures = output.failures.clone();
                            let errors = self.small(
                                ("log-errors", index),
                                "Jump to errors",
                                cx,
                                move |this, _, cx| {
                                    this.report(
                                        super::tools::Report::Text(
                                            "Failure context".into(),
                                            failures.clone(),
                                        ),
                                        cx,
                                    )
                                },
                            );
                            let all = text.clone();
                            let copy = self.button(
                                ("copy-log", index),
                                Btn::new(if output.earlier > 0 {
                                    "Copy last 1,500 lines"
                                } else {
                                    "Copy whole log"
                                })
                                .icon("copy"),
                                cx,
                                move |this, _, cx| {
                                    cx.write_to_clipboard(ClipboardItem::new_string(all.clone()));
                                    this.toast("Log copied.", cx);
                                },
                            );
                            div()
                                .flex()
                                .flex_col()
                                .gap(px(6.))
                                .pl(px(28.))
                                .child(
                                    div()
                                        .flex()
                                        .flex_wrap()
                                        .gap(px(6.))
                                        .child(copy)
                                        .child(errors)
                                        .when(active, |d| {
                                            d.child(faint("Newest first · refreshes every 10s"))
                                        }),
                                )
                                .when(start > 0, |d| {
                                    d.child(faint(format!("{start} earlier lines not shown")))
                                })
                                .child(
                                    mono()
                                        .p(px(10.))
                                        .rounded(px(8.))
                                        .bg(rgba(t.raise))
                                        .child(shown),
                                )
                        }
                        (None, Some(_)) if run.state().active() => {
                            muted("Following steps · waiting for GitHub to publish log output…")
                        }
                        (None, Some(error)) => problem(error),
                        _ => busy(),
                    });
                }
            }
        }

        let mut page = div()
            .id("run-page")
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .gap(px(10.))
            .p(px(14.))
            .overflow_y_scroll()
            .child(header)
            .children(self.pending_deployments(&run, cx))
            .child(jobs_card);
        if !artifacts.is_empty() || artifacts_error.is_some() {
            let mut list =
                panel().child(div().font_weight(FontWeight::SEMIBOLD).child("Artifacts"));
            list = list.children(artifacts_error.map(|e| problem(&e)));
            for (index, artifact) in artifacts.into_iter().enumerate() {
                let (wanted, repo) = (artifact.clone(), repo.clone());
                let get = (!artifact.expired).then(|| {
                    self.button(
                        ("artifact", index),
                        Btn::square("download", "Download"),
                        cx,
                        move |this, _, cx| this.download_artifact(wanted.clone(), &repo, cx),
                    )
                });
                list = list.child(
                    div()
                        .flex()
                        .items_center()
                        .gap(px(8.))
                        .child(icon("file", 13., t.text_3))
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .truncate()
                                .child(artifact.name.clone()),
                        )
                        .child(faint(bytes(artifact.size_in_bytes)))
                        .when(artifact.expired, |d| d.child(chip("Expired", None)))
                        .children(get),
                );
            }
            page = page.child(list);
        }
        page.into_any_element()
    }
}
