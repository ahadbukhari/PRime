//! What was picked: a pull request or issue with its header and actions, or one of the other pages.

use super::controls::*;
use super::diffview::Tab;
use super::theme::th;
use crate::app::state::Route;
use crate::app::Main;
use crate::model::*;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;

impl Main {
    pub(super) fn detail_pane(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let page = match self.location.top().cloned() {
            Some(Route::Item(item)) => self.item_page(&item, window, cx),
            Some(Route::Run(run)) => self.run_page(&run, cx),
            Some(Route::Commit(repo, sha)) => self.commit_page(&repo, &sha, cx),
            Some(Route::Discussion(repo, id)) => self.discussion_page(&repo, &id, cx),
            Some(Route::Repo(name)) => self.repo_page(&name, window, cx),
            Some(Route::Code(location)) => {
                let body = self.code_view(&location, cx);
                div()
                    .id("code-page")
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .p(px(14.))
                    .overflow_y_scroll()
                    .child(body)
                    .into_any_element()
            }
            Some(Route::Notification(note)) => {
                return card()
                    .flex_1()
                    .min_w_0()
                    .child(empty("inbox", &note.title, "Opening…"))
                    .into_any_element()
            }
            None => {
                return card()
                    .flex_1()
                    .min_w_0()
                    .child(empty(
                        "list",
                        "Nothing selected",
                        "Pick something from the list.",
                    ))
                    .into_any_element()
            }
        };
        card()
            .flex_1()
            .min_w_0()
            .overflow_hidden()
            .child(page)
            .into_any_element()
    }

    /// Reviewers, assignees or labels, with the button that changes them.
    /// What stands in the way of an open pull request, and the buttons that merge or move it on.
    /// It sits above the tabs, in reach without scrolling. The header says when one is over.
    pub(super) fn merge_box(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> Option<Div> {
        let item = detail.item.clone();
        if item.kind != ItemKind::PullRequest {
            return None;
        }
        if item.state != ItemState::Open {
            return self.finished_box(detail, cx);
        }
        let management = detail.management.clone();
        let mut card = panel()
            .flex_row()
            .flex_wrap()
            .items_center()
            .px(px(12.))
            .py(px(8.));
        let state = self.merging(&item, cx);
        let queued = state["isMergeQueueEnabled"] == true;
        let blocked = match item.mergeable.as_str() {
            "CONFLICTING" => Some("This branch has conflicts that must be resolved."),
            _ if item.is_draft => Some("This pull request is still a draft."),
            _ => None,
        };
        let standing = blocked.unwrap_or(match item.review {
            ReviewStatus::ChangesRequested => "Changes were requested.",
            ReviewStatus::ReviewRequired => "A review is required.",
            ReviewStatus::Approved => "These changes were approved.",
            ReviewStatus::None => "This branch can be merged.",
        });
        card = card.child(muted(standing).flex_1().min_w(px(180.)));
        if let Some((method, by)) = &management.auto_merge {
            let by = by.as_ref().map(|b| format!(" by {b}")).unwrap_or_default();
            card = card.child(chip(
                format!("Auto-merge ({}) enabled{by}", method.raw()),
                Some(th().blue),
            ));
        }
        let mut actions = div().flex().flex_wrap().gap(px(8.));
        if !item.merge_methods.is_empty() && !queued {
            let subject = item.clone();
            actions = actions.child(
                self.button(
                    "merge",
                    Btn::new("Merge pull request…")
                        .primary()
                        .enabled(blocked.is_none())
                        .busy(self.writing),
                    cx,
                    move |this, window, cx| this.open_merge(subject.clone(), false, window, cx),
                ),
            );
        }
        let simple: [(&str, &str, bool, &str); 4] = [
            (
                "ready",
                "Ready for review",
                management.can_mark_ready,
                "Marked ready for review.",
            ),
            (
                "draft",
                "Convert to draft",
                management.can_convert_to_draft,
                "Converted to a draft.",
            ),
            (
                "update",
                "Update branch",
                management.can_update_branch,
                "The branch is being updated.",
            ),
            (
                "auto-off",
                "Disable auto-merge",
                management.can_disable_auto_merge,
                "Auto-merge disabled.",
            ),
        ];
        for (name, text, can, done) in simple {
            if !can {
                continue;
            }
            let subject = item.clone();
            actions = actions.child(self.button(
                name,
                Btn::new(text).busy(self.writing),
                cx,
                move |this, _, cx| {
                    let (item, id) = (subject.clone(), subject.id.clone());
                    this.write(
                        cx,
                        done,
                        move |c| match name {
                            "ready" => c.mark_ready(&item),
                            "draft" => c.convert_to_draft(&item),
                            "update" => c.update_branch(&item),
                            _ => c.disable_auto_merge(&item),
                        },
                        move |this, cx| this.load_detail(&id, true, cx),
                    );
                },
            ));
        }
        if management.can_enable_auto_merge {
            let subject = item.clone();
            actions = actions.child(self.button(
                "auto-on",
                Btn::new("Enable auto-merge…"),
                cx,
                move |this, window, cx| this.open_merge(subject.clone(), true, window, cx),
            ));
        }
        let rows = self.merging_rows(&item, &state, detail.extras.can_write, cx);
        Some(
            card.child(actions).children(
                rows.into_iter()
                    .map(|row| div().w_full().child(row).into_any_element()),
            ),
        )
    }

    /// What is left once a pull request is over: its branch, and undoing a merge.
    fn finished_box(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> Option<Div> {
        let item = detail.item.clone();
        let branch = detail.extras.branch.clone();
        let revertible = item.state == ItemState::Merged && detail.extras.can_write;
        if branch.is_none() && !revertible {
            return None;
        }
        let standing = if item.state == ItemState::Merged {
            "This pull request was merged."
        } else {
            "This pull request was closed without merging."
        };
        let mut row = panel()
            .flex_row()
            .flex_wrap()
            .items_center()
            .px(px(12.))
            .py(px(8.))
            .child(muted(standing).flex_1().min_w(px(180.)));
        if let Some((ref_id, name)) = branch {
            let id = item.id.clone();
            let merged = item.state == ItemState::Merged;
            row = row.child(self.button(
                "delete-branch",
                Btn::new("Delete branch").icon("trash").busy(self.writing),
                cx,
                move |this, _, _| {
                    let (ref_id, id) = (ref_id.clone(), id.clone());
                    let unmerged = if merged {
                        ""
                    } else {
                        " It was not merged, so its commits may be lost."
                    };
                    this.confirm(
                        "Delete branch",
                        format!("Delete the branch {name}?{unmerged}"),
                        "Delete",
                        move |this: &mut Self, cx: &mut Context<Self>| {
                            let (ref_id, id) = (ref_id.clone(), id.clone());
                            this.write(
                                cx,
                                "Branch deleted.",
                                move |c| c.delete_branch(&ref_id),
                                move |this, cx| this.load_detail(&id, true, cx),
                            );
                        },
                    );
                },
            ));
        }
        if revertible {
            let subject = item.clone();
            row = row.child(self.button(
                "revert",
                Btn::new("Revert").busy(self.writing),
                cx,
                move |this, _, _| {
                    let item = subject.clone();
                    this.confirm(
                        "Revert",
                        format!("Open a pull request that reverts {}?", item.reference()),
                        "Open pull request",
                        move |this: &mut Self, cx: &mut Context<Self>| {
                            this.revert(item.clone(), cx)
                        },
                    );
                },
            ));
        }
        Some(row)
    }

    fn revert(&mut self, item: WorkItem, cx: &mut Context<Self>) {
        if self.demo {
            return self.toast("Changes are turned off in demo mode.", cx);
        }
        if self.writing {
            return;
        }
        self.writing = true;
        self.fetch(
            cx,
            move |c| c.revert(&item),
            |this, result, cx| {
                this.writing = false;
                match result {
                    Ok(created) => {
                        this.toast("Revert pull request opened.", cx);
                        this.open(Route::Item(Box::new(created)), cx);
                        this.refresh(false, cx);
                    }
                    Err(message) => this.banner = Some(message),
                }
            },
        );
    }

    fn item_page(
        &mut self,
        listed: &WorkItem,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        if listed.kind == ItemKind::Draft {
            let body = super::conversation::markdown("draft-body", &listed.body);
            return div()
                .id("draft")
                .flex()
                .flex_col()
                .flex_1()
                .gap(px(10.))
                .p(px(18.))
                .overflow_y_scroll()
                .child(title(&listed.title))
                .child(chip("Draft issue", None))
                .child(body)
                .into_any_element();
        }
        let load = self.store.details.get(&listed.id);
        let detail = load.and_then(|l| l.value.clone());
        let loading = load.is_some_and(|l| l.loading);
        let error = load.and_then(|l| l.error.clone());
        let item = detail
            .as_ref()
            .map_or_else(|| listed.clone(), |d| d.item.clone());

        let (state, color) = match item.state {
            _ if item.is_draft => ("Draft", t.text_3),
            ItemState::Open => ("Open", t.green),
            ItemState::Merged => ("Merged", t.purple),
            ItemState::Closed => ("Closed", t.red),
        };
        let url = item.url.clone();
        let open = self.button(
            "open-web",
            Btn::square("open", "Open on GitHub"),
            cx,
            move |_, _, cx| cx.open_url(&url),
        );
        let url = item.url.clone();
        let copy = self.button(
            "copy-url",
            Btn::square("copy", "Copy link"),
            cx,
            move |this, _, cx| {
                cx.write_to_clipboard(ClipboardItem::new_string(url.clone()));
                this.toast("Link copied.", cx);
            },
        );
        let expand = self.button(
            "expand",
            Btn::square("expand", "Use the whole window").on(self.expanded),
            cx,
            |this, _, _| this.expanded = !this.expanded,
        );
        let rename = detail
            .as_ref()
            .filter(|d| d.management.can_edit_title)
            .map(|_| {
                let item = item.clone();
                self.button(
                    "rename",
                    Btn::square("tag", "Edit title"),
                    cx,
                    move |this, window, cx| this.open_rename(item.clone(), window, cx),
                )
            });
        let branches = item
            .base_branch
            .as_ref()
            .zip(item.head_branch.as_ref())
            .map(|(base, head)| faint(format!("{head} → {base}")).min_w_0().truncate());
        let repo = item.repo.clone();
        let repo_link = self
            .pressable("repo-link", cx, move |this, _, cx| {
                this.open(Route::Repo(repo.clone()), cx)
            })
            .text_size(px(11.))
            .text_color(rgb(t.accent_text))
            .child(format!("{} #{}", item.repo, item.number));
        let header = div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(6.))
            .px(px(14.))
            .py(px(10.))
            .border_b_1()
            .border_color(rgba(t.line))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(item_icon(&item))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .font_family("Inter Display")
                            .text_size(px(17.))
                            .child(item.title.clone()),
                    )
                    .when(item.kind == ItemKind::PullRequest, |d| {
                        d.child(self.pull_tools(&item, cx))
                    })
                    .children(rename)
                    .child(copy)
                    .child(open)
                    .child(expand),
            )
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.))
                    .child(chip(state, Some(color)))
                    .when(
                        item.state == ItemState::Open && item.mergeable == "CONFLICTING",
                        |d| d.child(chip("Merge conflicts", Some(t.red))),
                    )
                    .child(repo_link)
                    .child(faint(format!(
                        "by {} · updated {}",
                        item.author,
                        ago(item.updated_at)
                    )))
                    .children(branches)
                    .when(item.kind == ItemKind::PullRequest, |d| {
                        d.child(
                            div()
                                .text_color(rgb(t.green))
                                .child(format!("+{}", item.additions)),
                        )
                        .child(
                            div()
                                .text_color(rgb(t.red))
                                .child(format!("−{}", item.deletions)),
                        )
                    }),
            );
        let Some(detail) = detail else {
            return div()
                .flex()
                .flex_col()
                .flex_1()
                .min_h_0()
                .child(header)
                .map(|d| match error {
                    Some(error) => d.child(problem(&error).m(px(14.))),
                    None if loading => d.child(busy()),
                    None => d.child(muted("Not loaded.").p(px(14.))),
                })
                .into_any_element();
        };
        let merge = self.merge_box(&detail, cx);
        let review = self.review_bar(&detail, cx);
        let is_pr = detail.item.kind == ItemKind::PullRequest;
        let tab = if is_pr {
            self.diff.tab
        } else {
            Tab::Conversation
        };
        let tabs = is_pr.then(|| {
            let files = format!("Files changed ({})", detail.total_files);
            let commits = match detail.item.commit_count {
                Some(count) => format!("Commits ({count})"),
                None => "Commits".into(),
            };
            self.segments(
                "detail-tab",
                &[
                    (Tab::Conversation, "Conversation"),
                    (Tab::Commits, commits.as_str()),
                    (Tab::Files, files.as_str()),
                ],
                tab,
                cx,
                {
                    let item = detail.item.clone();
                    move |this: &mut Self, tab, _: &mut Window, cx: &mut Context<Self>| {
                        this.diff.tab = tab;
                        if tab == Tab::Commits {
                            this.load_pull_commits(&item, false, cx);
                        }
                    }
                },
            )
        });
        let body = match tab {
            Tab::Conversation => self.conversation_tab(&detail, window, cx),
            Tab::Files => self.files_tab(&detail, window, cx),
            Tab::Commits => self.pull_commits_tab(&detail, cx),
        };
        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .child(header)
            .child(
                div()
                    .flex()
                    .flex_col()
                    .flex_none()
                    .gap(px(8.))
                    .px(px(14.))
                    .py(px(8.))
                    .children(merge)
                    .children(review)
                    .children(tabs.map(|tabs| div().flex().child(tabs))),
            )
            .children(error.map(|e| problem(&e).mx(px(14.))))
            .child(body)
            .into_any_element()
    }
}

impl Main {
    /// The checks, folded away unless one of them failed.
    pub(super) fn checks_card(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> Div {
        let t = th();
        let item = &detail.item;
        let count = detail.checks.len();
        let having = |status| detail.checks.iter().filter(|c| c.status == status).count();
        let (failed, running) = (having(CiStatus::Failure), having(CiStatus::Pending));
        let headline = if detail.unloaded_checks > 0 {
            let state = match (failed, running) {
                (0, 0) => "all passed".to_string(),
                (0, n) => format!("{n} still running"),
                (n, _) => format!("{n} failed"),
            };
            let all = count as i64 + detail.unloaded_checks;
            format!("{count} of {all} checks loaded: {state}")
        } else if failed > 0 {
            format!("{failed} of {count} checks failed")
        } else if running > 0 {
            format!("{running} of {count} checks still running")
        } else if count == 1 {
            "1 check passed".into()
        } else {
            format!("All {count} checks passed")
        };
        let overall = if failed > 0 {
            CiStatus::Failure
        } else if running > 0 {
            CiStatus::Pending
        } else {
            CiStatus::Success
        };
        let id = item.id.clone();
        let open = (failed > 0) != self.toggled_checks.contains(&id);
        let mut card = panel().child(
            self.pressable("checks-head", cx, move |this, _, _| {
                if !this.toggled_checks.remove(&id) {
                    this.toggled_checks.insert(id.clone());
                }
            })
            .flex()
            .items_center()
            .gap(px(8.))
            .child(icon(if open { "chevron" } else { "right" }, 12., t.text_3))
            .child(dot(ci_color(overall).unwrap_or(t.text_3)))
            .child(div().font_weight(FontWeight::SEMIBOLD).child(headline)),
        );
        if !open {
            return card;
        }
        for (index, check) in detail.checks.iter().enumerate() {
            let url = check.url.clone();
            card = card.child(
                self.pressable(("check", index), cx, move |_, _, cx| {
                    if !url.is_empty() {
                        cx.open_url(&url)
                    }
                })
                .flex()
                .items_center()
                .gap(px(8.))
                .child(dot(ci_color(check.status).unwrap_or(t.text_3)))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .truncate()
                        .child(check.name.clone()),
                )
                .child(faint(check.outcome.clone())),
            );
        }
        if detail.unloaded_checks > 0 {
            let url = format!("{}/checks", item.url);
            card = card.child(self.button(
                "all-checks",
                Btn::new(format!("{} more checks on GitHub", detail.unloaded_checks)).icon("open"),
                cx,
                move |_, _, cx| cx.open_url(&url),
            ));
        }
        card
    }

    /// Who is involved, one line for each kind, as a card above the history.
    pub(super) fn people_card(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> Div {
        let t = th();
        let management = &detail.management;
        let line = |name: &'static str| {
            div()
                .flex()
                .items_center()
                .gap(px(8.))
                .child(faint(name).w(px(90.)).flex_none())
        };
        let mut card = panel();
        let editable = [
            (
                ManagedList::Reviewers,
                management.can_request_reviews,
                "Reviewers",
            ),
            (ManagedList::Assignees, management.can_assign, "Assignees"),
            (ManagedList::Labels, management.can_label, "Labels"),
        ];
        for (index, (list, can, name)) in editable.into_iter().enumerate() {
            let shown: Vec<AnyElement> = match list {
                ManagedList::Reviewers => detail
                    .reviewers
                    .iter()
                    .map(|r| {
                        let color = match r.state.as_str() {
                            "APPROVED" => Some(t.green),
                            "CHANGES_REQUESTED" => Some(t.red),
                            "REQUESTED" => Some(t.amber),
                            _ => None,
                        };
                        div()
                            .flex()
                            .items_center()
                            .gap(px(4.))
                            .child(self.avatar(&r.login, 18., cx))
                            .child(chip(r.login.clone(), color))
                            .into_any_element()
                    })
                    .collect(),
                ManagedList::Assignees => detail
                    .assignees
                    .iter()
                    .map(|a| {
                        div()
                            .flex()
                            .items_center()
                            .gap(px(4.))
                            .child(self.avatar(a, 18., cx))
                            .child(a.clone())
                            .into_any_element()
                    })
                    .collect(),
                ManagedList::Labels => detail
                    .item
                    .labels
                    .iter()
                    .map(|l| label_chip(&l.name, &l.color).into_any_element())
                    .collect(),
            };
            let issue_labels =
                list == ManagedList::Labels && detail.item.kind != ItemKind::PullRequest;
            if (shown.is_empty() && !can) || (issue_labels && !can) {
                continue;
            }
            let selected: Vec<String> = match list {
                ManagedList::Reviewers => detail
                    .reviewers
                    .iter()
                    .filter(|r| r.state == "REQUESTED")
                    .map(|r| r.request_id.clone())
                    .collect(),
                ManagedList::Assignees => detail.assignees.clone(),
                ManagedList::Labels => detail.item.labels.iter().map(|l| l.name.clone()).collect(),
            };
            let item = detail.item.clone();
            let edit = can.then(|| {
                self.button(
                    ("manage", index),
                    Btn::square("gear", format!("Edit {}", name.to_lowercase())),
                    cx,
                    move |this, window, cx| {
                        this.open_manage(list, item.clone(), selected.clone(), window, cx);
                    },
                )
            });
            let none = shown.is_empty().then(|| muted("None yet"));
            card = card.child(
                line(name)
                    .child(
                        div()
                            .flex()
                            .flex_wrap()
                            .flex_1()
                            .min_w_0()
                            .items_center()
                            .gap(px(8.))
                            .children(shown)
                            .children(none),
                    )
                    .children(edit),
            );
        }
        if !detail.participants.is_empty() {
            let faces: Vec<Div> = detail
                .participants
                .iter()
                .map(|p| self.avatar(p, 20., cx))
                .collect();
            card = card.child(
                line("Participants").child(div().flex().flex_wrap().gap(px(5.)).children(faces)),
            );
        }
        card
    }

    /// Approving and asking for changes, and what is waiting to be sent with a review.
    pub(super) fn review_bar(
        &mut self,
        detail: &ItemDetail,
        cx: &mut Context<Self>,
    ) -> Option<Div> {
        let item = detail.item.clone();
        if item.kind != ItemKind::PullRequest || item.state != ItemState::Open {
            return None;
        }
        let mine = self
            .store
            .viewer
            .as_ref()
            .is_some_and(|v| v.login == item.author);
        let pending = self.drafts.get(&item.id).map_or(0, |d| d.comments.len());
        if mine && pending == 0 {
            return None;
        }
        let mut row = div().flex().flex_wrap().items_center().gap(px(8.));
        if !mine {
            for (id, text, verdict) in [
                ("approve", "Approve", Verdict::Approve),
                (
                    "request-changes",
                    "Request Changes",
                    Verdict::RequestChanges,
                ),
            ] {
                let subject = item.clone();
                let button = Btn::new(text);
                let button = if verdict == Verdict::Approve {
                    button.icon("check").primary()
                } else {
                    button.icon("comment")
                };
                row = row.child(self.button(id, button, cx, move |this, window, cx| {
                    this.open_review(subject.clone(), verdict, window, cx);
                }));
            }
        }
        if pending > 0 {
            let id = item.id.clone();
            let s = if pending == 1 { "" } else { "s" };
            let discard = self.button(
                "discard-review",
                Btn::new("Discard").danger(),
                cx,
                move |this, _, _| {
                    let id = id.clone();
                    let text = format!("Discard {pending} pending comment{s}?");
                    this.confirm(
                        "Discard",
                        text,
                        "Discard",
                        move |this: &mut Self, _: &mut Context<Self>| {
                            this.drafts.remove(&id);
                            this.diff.leave();
                            this.save_drafts();
                        },
                    );
                },
            );
            let subject = item.clone();
            let verdict = if mine {
                Verdict::Comment
            } else {
                Verdict::Approve
            };
            let finish = self.button(
                "finish-review",
                Btn::new("Finish Review…").on(true),
                cx,
                move |this, window, cx| {
                    this.open_review(subject.clone(), verdict, window, cx);
                },
            );
            row = row
                .child(div().flex_1())
                .child(chip(
                    format!("{pending} pending comment{s}"),
                    Some(th().amber),
                ))
                .child(discard)
                .child(finish);
        }
        Some(row)
    }
}
