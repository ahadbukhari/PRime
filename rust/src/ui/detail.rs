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
    fn facts(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> Div {
        let t = th();
        let management = &detail.management;
        let mut row = div().flex().flex_wrap().items_center().gap(px(6.));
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
                        chip(r.login.clone(), color).into_any_element()
                    })
                    .collect(),
                ManagedList::Assignees => detail
                    .assignees
                    .iter()
                    .map(|a| chip(a.clone(), None).into_any_element())
                    .collect(),
                ManagedList::Labels => detail
                    .item
                    .labels
                    .iter()
                    .map(|l| label_chip(&l.name, &l.color).into_any_element())
                    .collect(),
            };
            if shown.is_empty() && !can {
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
            row = row
                .child(faint(name.to_uppercase()))
                .children(shown)
                .children(edit)
                .child(div().w(px(8.)));
        }
        if let Some(milestone) = &detail.milestone {
            row = row
                .child(faint("MILESTONE"))
                .child(chip(milestone.clone(), None));
        }
        if !detail.participants.is_empty() {
            row = row.child(faint(format!("{} participants", detail.participants.len())));
        }
        row
    }

    /// Checks, what stands in the way, and the buttons that merge or move a pull request on.
    pub(super) fn merge_box(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let item = detail.item.clone();
        let management = detail.management.clone();
        let mut card = panel();
        if !detail.checks.is_empty() {
            let failed = detail
                .checks
                .iter()
                .filter(|c| c.status == CiStatus::Failure)
                .count();
            let pending = detail
                .checks
                .iter()
                .filter(|c| c.status == CiStatus::Pending)
                .count();
            let summary = match (failed, pending) {
                (0, 0) => "All checks have passed".to_string(),
                (0, 1) => "1 check still running".into(),
                (0, p) => format!("{p} checks still running"),
                (1, _) => "1 check failed".into(),
                (f, _) => format!("{f} checks failed"),
            };
            card = card.child(div().font_weight(FontWeight::SEMIBOLD).child(summary));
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
                card = card.child(
                    self.button(
                        "all-checks",
                        Btn::new(format!("{} more checks on GitHub", detail.unloaded_checks))
                            .icon("open"),
                        cx,
                        move |_, _, cx| cx.open_url(&url),
                    ),
                );
            }
        }
        if item.state != ItemState::Open {
            let text = if item.state == ItemState::Merged {
                "This pull request has been merged."
            } else {
                "This pull request is closed."
            };
            return card.child(muted(text)).into_any_element();
        }
        let blocked = match item.mergeable.as_str() {
            "CONFLICTING" => Some("This branch has conflicts that must be resolved."),
            _ if item.is_draft => Some("This pull request is still a draft."),
            _ => None,
        };
        card = card.child(muted(blocked.unwrap_or(match item.review {
            ReviewStatus::ChangesRequested => "Changes were requested.",
            ReviewStatus::ReviewRequired => "A review is required.",
            ReviewStatus::Approved => "These changes were approved.",
            ReviewStatus::None => "This branch can be merged.",
        })));
        if let Some((method, by)) = &management.auto_merge {
            let by = by.as_ref().map(|b| format!(" by {b}")).unwrap_or_default();
            card = card.child(chip(
                format!("Auto-merge ({}) enabled{by}", method.raw()),
                Some(t.blue),
            ));
        }
        let mut actions = div().flex().flex_wrap().gap(px(8.));
        if !item.merge_methods.is_empty() {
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
        card.child(actions).into_any_element()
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
        let facts = self.facts(&detail, cx);
        let is_pr = detail.item.kind == ItemKind::PullRequest;
        let tab = if is_pr {
            self.diff.tab
        } else {
            Tab::Conversation
        };
        let tabs = is_pr.then(|| {
            let files = format!("Files changed ({})", detail.total_files);
            self.segments(
                "detail-tab",
                &[
                    (Tab::Conversation, "Conversation"),
                    (Tab::Files, files.as_str()),
                ],
                tab,
                cx,
                |this, tab, _, _| this.diff.tab = tab,
            )
        });
        let body = match tab {
            Tab::Conversation => self.conversation_tab(&detail, window, cx),
            Tab::Files => self.files_tab(&detail, window, cx),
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
                    .child(facts)
                    .children(tabs.map(|tabs| div().flex().child(tabs))),
            )
            .children(error.map(|e| problem(&e).mx(px(14.))))
            .child(body)
            .into_any_element()
    }
}
