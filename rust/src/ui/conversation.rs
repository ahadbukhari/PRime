//! The description and everything said after it: comments, reviews, threads, commits and events.

use super::controls::*;
use super::sheets::EditTarget;
use super::theme::th;
use crate::app::state::Route;
use crate::app::Main;
use crate::model::*;
use gpui_kit::component::input::Textarea;
use gpui_kit::component::text::TextView;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;

/// Markdown as GitHub writes it, selectable.
pub fn markdown(id: impl Into<ElementId>, text: &str) -> TextView {
    TextView::markdown(id, SharedString::from(text.to_string())).selectable(true)
}

fn hashed(text: &str) -> usize {
    use std::hash::{Hash, Hasher};
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    text.hash(&mut hasher);
    hasher.finish() as usize
}

impl Main {
    fn reactions(&mut self, subject: &str, reactions: &[Reaction], cx: &mut Context<Self>) -> Div {
        let key = hashed(subject);
        let chips: Vec<AnyElement> = reactions
            .iter()
            .enumerate()
            .map(|(index, r)| {
                let (subject, content, mine) = (subject.to_string(), r.content.clone(), r.mine);
                self.button(
                    ("reaction", key.wrapping_add(index)),
                    Btn::new(format!("{} {}", emoji(&r.content), r.count)).on(mine),
                    cx,
                    move |this, _, cx| this.react(&subject, &content, !mine, cx),
                )
                .into_any_element()
            })
            .collect();
        let menu = self.menu_key.as_deref() == Some(subject);
        let subject = subject.to_string();
        let add = self.button(
            ("react", key),
            Btn::new("☺").tip("Add a reaction").on(menu),
            cx,
            {
                let subject = subject.clone();
                move |this, _, _| {
                    this.menu_key =
                        (this.menu_key.as_ref() != Some(&subject)).then(|| subject.clone())
                }
            },
        );
        let mine: Vec<String> = reactions
            .iter()
            .filter(|r| r.mine)
            .map(|r| r.content.clone())
            .collect();
        let picker = menu.then(|| {
            div()
                .flex()
                .flex_wrap()
                .gap(px(4.))
                .children(
                    REACTIONS
                        .iter()
                        .enumerate()
                        .map(|(index, (content, face))| {
                            let (subject, content) = (subject.clone(), content.to_string());
                            let added = mine.contains(&content);
                            self.button(
                                ("pick", index),
                                Btn::new(*face).on(added),
                                cx,
                                move |this, _, cx| {
                                    this.menu_key = None;
                                    this.react(&subject, &content, !added, cx);
                                },
                            )
                        }),
                )
        });
        div()
            .flex()
            .flex_wrap()
            .items_center()
            .gap(px(5.))
            .children(chips)
            .child(add)
            .children(picker)
    }

    fn react(&mut self, subject: &str, content: &str, added: bool, cx: &mut Context<Self>) {
        let (subject, content, id) = (
            subject.to_string(),
            content.to_string(),
            self.diff.item.clone(),
        );
        self.write(
            cx,
            "",
            move |c| c.set_reaction(&content, &subject, added),
            move |this, cx| this.load_detail(&id, true, cx),
        );
    }

    /// Puts the words, quoted, under what is already being written.
    fn quote(&mut self, body: &str, window: &mut Window, cx: &mut Context<Self>) {
        let quoted: String = body.lines().map(|l| format!("> {l}\n")).collect();
        let written = self.fields.comment.read(cx).value().to_string();
        let gap = if written.is_empty() { "" } else { "\n\n" };
        super::set_area(
            &self.fields.comment,
            &format!("{written}{gap}{quoted}\n"),
            window,
            cx,
        );
        self.diff.preview = false;
    }

    /// Whether the viewer wrote it, or may change what others wrote here.
    fn may_change(&self, author: &str) -> bool {
        let mine = self
            .store
            .viewer
            .as_ref()
            .is_some_and(|v| v.login == author);
        mine || self.shown_detail().is_some_and(|d| d.extras.can_write)
    }

    /// The Edit button, and Delete where GitHub allows it.
    fn change_buttons(
        &mut self,
        target: EditTarget,
        key: usize,
        body: &str,
        cx: &mut Context<Self>,
    ) -> Vec<AnyElement> {
        let (edited, text) = (target.clone(), body.to_string());
        let mut buttons = vec![self
            .button(
                ("edit", key),
                Btn::new("Edit"),
                cx,
                move |this, window, cx| this.open_edit(edited.clone(), &text, window, cx),
            )
            .into_any_element()];
        let EditTarget::Comment(kind, id) = target else {
            return buttons;
        };
        if kind == CommentKind::Review {
            return buttons;
        }
        let delete = self.button(
            ("delete", key),
            Btn::square("trash", "Delete comment"),
            cx,
            move |this, _, _| {
                let id = id.clone();
                this.confirm(
                    "Delete comment",
                    "Delete this comment? This can’t be undone.",
                    "Delete",
                    move |this: &mut Self, cx: &mut Context<Self>| {
                        let (id, item) = (id.clone(), this.diff.item.clone());
                        this.write(
                            cx,
                            "Comment deleted.",
                            move |c| c.delete_comment(kind, &id),
                            move |this, cx| this.load_detail(&item, true, cx),
                        );
                    },
                );
            },
        );
        buttons.push(delete.into_any_element());
        buttons
    }

    /// Commits what a review comment suggests, where that can still be done.
    fn suggestion_button(
        &mut self,
        thread: &ReviewThread,
        comment: &Comment,
        cx: &mut Context<Self>,
    ) -> Option<Div> {
        let replacement = suggestion_in(&comment.body)?;
        let detail = self.shown_detail()?;
        let item = detail.item.clone();
        let may = self.may_change(&item.author);
        if !may
            || thread.outdated
            || thread.side != Side::Right
            || item.kind != ItemKind::PullRequest
            || item.state != ItemState::Open
        {
            return None;
        }
        let (thread, author) = (thread.id.clone(), comment.author.clone());
        let button = self.button(
            ("suggestion", hashed(&comment.id)),
            Btn::new("Commit suggestion")
                .icon("commit")
                .busy(self.writing),
            cx,
            move |this, _, _| {
                let (item, thread) = (item.clone(), thread.clone());
                let (replacement, author) = (replacement.clone(), author.clone());
                let text = format!("Commit @{author}’s suggestion to this pull request’s branch?");
                this.confirm(
                    "Commit suggestion",
                    text,
                    "Commit",
                    move |this: &mut Self, cx: &mut Context<Self>| {
                        let (item, thread) = (item.clone(), thread.clone());
                        let (replacement, author) = (replacement.clone(), author.clone());
                        let id = item.id.clone();
                        this.write(
                            cx,
                            "Suggestion committed.",
                            move |c| c.apply_suggestion(&item, &thread, &replacement, &author),
                            move |this, cx| {
                                this.load_detail(&id, true, cx);
                                this.refresh(false, cx);
                            },
                        );
                    },
                );
            },
        );
        Some(div().flex().child(button))
    }

    pub(super) fn comment_card(
        &mut self,
        comment: &Comment,
        opening: bool,
        cx: &mut Context<Self>,
    ) -> Div {
        let t = th();
        let key = hashed(&comment.id);
        let avatar = self.avatar(&comment.author, 22., cx);
        let verdict = match comment.review_state.as_deref() {
            Some("APPROVED") => Some(("Approved", t.green)),
            Some("CHANGES_REQUESTED") => Some(("Requested changes", t.red)),
            Some("COMMENTED") => Some(("Reviewed", t.text_3)),
            Some("DISMISSED") => Some(("Review dismissed", t.text_3)),
            _ => None,
        };
        let association = comment
            .association
            .as_deref()
            .filter(|a| !matches!(*a, "NONE" | ""))
            .map(|a| chip(a.replace('_', " ").to_lowercase(), None));
        let body = comment.body.clone();
        let quote = self.button(
            ("quote", key),
            Btn::square("comment", "Quote reply").enabled(!body.is_empty()),
            cx,
            move |this, window, cx| this.quote(&body, window, cx),
        );
        let text = comment.body.clone();
        let copy_text = self.button(
            ("copy-text", key),
            Btn::square("copy", "Copy text").enabled(!text.is_empty()),
            cx,
            move |this, _, cx| {
                cx.write_to_clipboard(ClipboardItem::new_string(text.clone()));
                this.toast("Text copied.", cx);
            },
        );
        let link = comment.url.clone();
        let copy_link = self.button(
            ("copy-link", key),
            Btn::square("tag", "Copy link").enabled(!link.is_empty()),
            cx,
            move |this, _, cx| {
                cx.write_to_clipboard(ClipboardItem::new_string(link.clone()));
                this.toast("Link copied.", cx);
            },
        );
        let url = comment.url.clone();
        let open = self.button(
            ("open-comment", key),
            Btn::square("open", "Open on GitHub").enabled(!url.is_empty()),
            cx,
            move |_, _, cx| cx.open_url(&url),
        );
        let reactions =
            (!comment.id.is_empty()).then(|| self.reactions(&comment.id, &comment.reactions, cx));
        let target = if opening {
            self.shown_detail()
                .map(|d| EditTarget::Body(Box::new(d.item.clone())))
        } else {
            let kind = match comment.review_state {
                Some(_) => CommentKind::Review,
                None => CommentKind::Talk,
            };
            (!comment.id.is_empty() && !comment.body.is_empty())
                .then(|| EditTarget::Comment(kind, comment.id.clone()))
        };
        let changes = match target {
            Some(target) if self.may_change(&comment.author) => {
                self.change_buttons(target, key, &comment.body, cx)
            }
            _ => Vec::new(),
        };
        panel()
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(avatar)
                    .child(
                        div()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(comment.author.clone()),
                    )
                    .child(faint(ago(comment.created_at)))
                    .children(association)
                    .children(verdict.map(|v| chip(v.0, Some(v.1))))
                    .child(div().flex_1())
                    .children(changes)
                    .child(quote)
                    .child(copy_text)
                    .child(copy_link)
                    .child(open),
            )
            .map(|d| {
                if comment.body.is_empty() {
                    d.when(opening, |d| d.child(muted("No description provided.")))
                } else {
                    d.child(markdown(("body", key), &comment.body))
                }
            })
            .children(reactions)
    }

    pub(super) fn thread_card(
        &mut self,
        thread: &ReviewThread,
        with_hunk: bool,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Div {
        let t = th();
        let key = hashed(&thread.id);
        let open = self.open_threads.contains(&thread.id) == thread.resolved;
        let id = thread.id.clone();
        let toggle = self.button(
            ("thread-fold", key),
            Btn::square(if open { "chevron" } else { "right" }, "Fold"),
            cx,
            move |this, _, _| {
                if !this.open_threads.remove(&id) {
                    this.open_threads.insert(id.clone());
                }
            },
        );
        let place = match thread.line {
            Some(line) => format!("{} · line {line}", thread.path),
            None => thread.path.clone(),
        };
        let mut card = panel()
            .p(px(10.))
            .font_family("Inter")
            .text_size(px(13.))
            .line_height(relative(1.45))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(toggle)
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .truncate()
                            .text_size(px(12.))
                            .child(place),
                    )
                    .when(thread.outdated, |d| {
                        d.child(chip("Outdated", Some(t.amber)))
                    })
                    .when(thread.resolved, |d| {
                        d.child(chip("Resolved", Some(t.purple)))
                    }),
            );
        if !open {
            return card;
        }
        if with_hunk && !thread.diff_hunk.is_empty() {
            // The last few lines are what was commented on.
            let lines: Vec<&str> = thread.diff_hunk.lines().collect();
            card = card.child(
                div()
                    .p(px(8.))
                    .rounded(px(8.))
                    .bg(rgba(t.raise))
                    .font_family("Menlo")
                    .text_size(px(11.))
                    .children(lines[lines.len().saturating_sub(4)..].iter().map(|line| {
                        let color = match line.chars().next() {
                            Some('+') => t.green,
                            Some('-') => t.red,
                            _ => t.text_2,
                        };
                        div().text_color(rgb(color)).child(line.to_string())
                    })),
            );
        }
        for comment in &thread.comments {
            let avatar = self.avatar(&comment.author, 18., cx);
            let comment_key = hashed(&comment.id);
            let reactions = self.reactions(&comment.id, &comment.reactions, cx);
            let changes = if self.may_change(&comment.author) {
                let target = EditTarget::Comment(CommentKind::Line, comment.id.clone());
                self.change_buttons(target, comment_key, &comment.body, cx)
            } else {
                Vec::new()
            };
            let suggestion = self.suggestion_button(thread, comment, cx);
            card = card.child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(5.))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(7.))
                            .child(avatar)
                            .child(
                                div()
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .child(comment.author.clone()),
                            )
                            .child(faint(ago(comment.created_at)))
                            .child(div().flex_1())
                            .children(changes),
                    )
                    .child(markdown(("thread-body", comment_key), &comment.body))
                    .children(suggestion)
                    .child(reactions),
            );
        }
        let replying = self.diff.reply_to.as_deref() == Some(&thread.id);
        let thread_id = thread.id.clone();
        let reply = (thread.can_reply && !replying).then(|| {
            self.button(
                ("reply", key),
                Btn::new("Reply"),
                cx,
                move |this, window, cx| {
                    this.diff.range = None;
                    this.diff.reply_to = Some(thread_id.clone());
                    super::set_area(&this.fields.reply, "", window, cx);
                },
            )
        });
        let resolvable = if thread.resolved {
            thread.can_unresolve
        } else {
            thread.can_resolve
        };
        let (thread_id, resolved) = (thread.id.clone(), thread.resolved);
        let resolve = resolvable.then(|| {
            let text = if resolved {
                "Unresolve"
            } else {
                "Resolve conversation"
            };
            self.button(
                ("resolve", key),
                Btn::new(text).busy(self.writing),
                cx,
                move |this, _, cx| {
                    let (thread, id) = (thread_id.clone(), this.diff.item.clone());
                    this.open_threads.remove(&thread);
                    this.write(
                        cx,
                        "",
                        move |c| c.set_resolved(!resolved, &thread),
                        move |this, cx| this.load_detail(&id, true, cx),
                    );
                },
            )
        });
        if replying {
            let thread_id = thread.id.clone();
            let cancel = self.button(
                ("reply-cancel", key),
                Btn::new("Cancel"),
                cx,
                |this, _, _| this.diff.reply_to = None,
            );
            let send = self.button(
                ("reply-send", key),
                Btn::new("Reply").primary().busy(self.writing),
                cx,
                move |this, _, cx| {
                    let body = this.fields.reply.read(cx).value().trim().to_string();
                    if body.is_empty() {
                        return;
                    }
                    let (thread, id) = (thread_id.clone(), this.diff.item.clone());
                    this.write(
                        cx,
                        "Reply posted.",
                        move |c| c.reply(&thread, &body),
                        move |this, cx| {
                            this.diff.reply_to = None;
                            this.load_detail(&id, true, cx)
                        },
                    );
                },
            );
            card = card
                .child(Textarea::new(&self.fields.reply).h(px(80.)))
                .child(
                    div()
                        .flex()
                        .justify_end()
                        .gap(px(8.))
                        .child(cancel)
                        .child(send),
                );
        }
        card.child(div().flex().gap(px(8.)).children(reply).children(resolve))
    }

    fn activity_event(
        &mut self,
        index: usize,
        event: &crate::model::Event,
        labels: &[&Label],
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let (symbol, color) = match event.kind.as_str() {
            "LabeledEvent" | "UnlabeledEvent" => ("tag", t.text_2),
            "AssignedEvent" | "UnassignedEvent" => ("user", t.text_2),
            "CrossReferencedEvent" => ("comment", t.blue),
            "MergedEvent" => ("pr", t.purple),
            "ClosedEvent" => ("check", t.purple),
            "ReopenedEvent" => ("restart", t.green),
            "HeadRefForcePushedEvent" => ("commit", t.amber),
            "ReadyForReviewEvent" | "ReviewRequestedEvent" => ("eye", t.green),
            "ConvertToDraftEvent" => ("pr", t.text_3),
            _ => ("list", t.text_2),
        };
        let mut content = div()
            .flex()
            .flex_1()
            .min_w_0()
            .flex_wrap()
            .items_center()
            .gap(px(6.))
            .text_size(px(13.))
            .child(self.avatar(&event.actor, 18., cx))
            .child(
                div()
                    .font_weight(FontWeight::SEMIBOLD)
                    .child(event.actor.clone()),
            );
        if labels.is_empty() {
            content = content.child(
                muted(event.text.clone())
                    .min_w_0()
                    .when(!event.url.is_empty(), |d| d.text_color(rgb(t.blue))),
            );
        } else {
            let verb = if event.kind == "LabeledEvent" {
                "added"
            } else {
                "removed"
            };
            content = content
                .child(muted(verb))
                .children(labels.iter().map(|l| label_chip(&l.name, &l.color)));
        }
        if let Some(date) = event.date {
            content = content.child(faint(ago(Some(date))));
        }
        let url = event.url.clone();
        let line = div()
            .flex()
            .items_center()
            .gap(px(10.))
            .py(px(6.))
            .pr(px(8.))
            .child(
                div()
                    .size(px(26.))
                    .flex_none()
                    .rounded_full()
                    .bg(rgb(t.card))
                    .p(px(2.))
                    .child(
                        div()
                            .size_full()
                            .rounded_full()
                            .bg(rgba(color << 8 | 0x1c))
                            .flex()
                            .items_center()
                            .justify_center()
                            .child(icon(symbol, 13., color)),
                    ),
            )
            .child(content);
        if url.is_empty() {
            line.into_any_element()
        } else {
            line.id(("event", index))
                .cursor_pointer()
                .rounded(px(6.))
                .hover(|d| d.bg(rgba(t.raise)))
                .child(icon("open", 12., t.blue))
                .on_click(move |_, _, cx| cx.open_url(&url))
                .into_any_element()
        }
    }

    fn commit_line(
        &self,
        index: usize,
        commit: &CommitEntry,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let (repo, sha) = (
            self.shown_detail()
                .map(|d| d.item.repo.clone())
                .unwrap_or_default(),
            commit.sha.clone(),
        );
        self.pressable(("commit", index), cx, move |this, _, cx| {
            this.open(Route::Commit(repo.clone(), sha.clone()), cx)
        })
        .flex()
        .flex_none()
        .items_center()
        .gap(px(8.))
        .px(px(10.))
        .py(px(2.))
        .rounded(px(6.))
        .hover(|d| d.bg(rgba(t.raise_2)))
        .child(div().bg(rgb(t.card)).child(icon("commit", 14., t.text_3)))
        .child(
            div()
                .flex_1()
                .min_w_0()
                .truncate()
                .child(commit.headline.clone()),
        )
        .when_some(ci_color(commit.status), |d, color| d.child(dot(color)))
        .child(faint(format!("{} · {}", commit.author, ago(commit.date))))
        .child(
            div()
                .font_family("Menlo")
                .text_size(px(11.))
                .text_color(rgb(t.text_2))
                .child(commit.sha.clone()),
        )
        .into_any_element()
    }

    pub(super) fn post_comment(
        &mut self,
        item: WorkItem,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let body = self.fields.comment.read(cx).value().trim().to_string();
        if body.is_empty() || self.writing {
            return;
        }
        let id = item.id.clone();
        let handle = window.window_handle();
        self.write(
            cx,
            "Comment posted.",
            move |c| c.post_comment(&item, &body),
            move |this, cx| {
                this.save_note(format!("comment:{id}"), String::new(), String::new());
                if this.diff.item == id {
                    let field = this.fields.comment.clone();
                    cx.defer(move |cx| {
                        let _ = handle
                            .update(cx, |_, window, cx| super::set_area(&field, "", window, cx));
                    });
                }
                this.load_detail(&id, true, cx);
            },
        );
    }

    /// How much was said, committed and by how many.
    fn summary(detail: &ItemDetail) -> String {
        let (mut comments, mut commits) = (0, 0);
        for entry in &detail.timeline {
            match entry {
                Entry::Comment(c) => {
                    comments += usize::from(!c.body.is_empty())
                        + c.threads.iter().map(|t| t.comments.len()).sum::<usize>();
                }
                Entry::Thread(t) => comments += t.comments.len(),
                Entry::Commit(_) => commits += 1,
                Entry::Event(_) => {}
            }
        }
        let counted = |n: usize, what: &str| format!("{n} {what}{}", if n == 1 { "" } else { "s" });
        let mut parts = vec![counted(comments, "comment")];
        if detail.item.kind == ItemKind::PullRequest {
            parts.push(counted(commits, "commit"));
        }
        if !detail.participants.is_empty() {
            parts.push(counted(detail.participants.len(), "participant"));
        }
        let partial = detail.truncated || detail.unloaded_threads > 0;
        let tail = if partial { " in what’s loaded" } else { "" };
        format!("{}{tail}", parts.join(" · "))
    }

    /// The box for a new comment, and what can be said with it.
    fn composer(&mut self, detail: &ItemDetail, cx: &mut Context<Self>) -> AnyElement {
        let item = detail.item.clone();
        let written = self.fields.comment.read(cx).value().to_string();
        let preview = self.diff.preview;
        let modes = self.segments(
            "compose",
            &[(false, "Write"), (true, "Preview")],
            preview,
            cx,
            |this, preview, _, _| {
                this.diff.preview = preview;
            },
        );
        let body = if preview {
            let text = if written.trim().is_empty() {
                "Nothing to preview".to_string()
            } else {
                written
            };
            div()
                .min_h(px(100.))
                .p(px(8.))
                .child(markdown("preview", &text))
                .into_any_element()
        } else {
            Textarea::new(&self.fields.comment)
                .h(px(100.))
                .into_any_element()
        };
        let formats = [
            ("bold", "Bold", "**bold text**"),
            ("code-mark", "Code", "`code`"),
            ("quote-mark", "Quote", "\n> quote"),
            ("task-mark", "Task List", "\n- [ ] task"),
        ]
        .into_iter()
        .map(|(id, name, text)| {
            self.button(id, Btn::new(name), cx, move |this, window, cx| {
                let written = this.fields.comment.read(cx).value().to_string();
                // Lines of their own don't need one before them in an empty box.
                let text = if written.is_empty() {
                    text.trim_start()
                } else {
                    text
                };
                super::set_area(
                    &this.fields.comment,
                    &format!("{written}{text}"),
                    window,
                    cx,
                );
                this.diff.preview = false;
            })
        })
        .collect::<Vec<_>>();
        let mut actions = div().flex().flex_wrap().justify_end().gap(px(8.));
        if item.state != ItemState::Merged {
            let open = item.state == ItemState::Open;
            let noun = if item.kind == ItemKind::PullRequest {
                "pull request"
            } else {
                "issue"
            };
            let text = if open {
                format!("Close {noun}")
            } else {
                format!("Reopen {noun}")
            };
            let subject = item.clone();
            actions = actions.child(self.button(
                "state",
                Btn::new(text).danger().busy(self.writing),
                cx,
                move |this, _, cx| {
                    let (item, id) = (subject.clone(), subject.id.clone());
                    let message = if open { "Closed." } else { "Reopened." };
                    let act = move |this: &mut Self, cx: &mut Context<Self>| {
                        let (item, id) = (item.clone(), id.clone());
                        let repo = item.repo.clone();
                        this.write(
                            cx,
                            message,
                            move |c| c.set_state(&item, !open),
                            move |this, cx| {
                                this.repo_items_changed(&repo, cx);
                                this.load_detail(&id, true, cx);
                                this.refresh(false, cx);
                            },
                        );
                    };
                    if open {
                        let text = format!("Close {}?", subject.reference());
                        this.confirm("Close", text, "Close", act);
                    } else {
                        act(this, cx);
                    }
                },
            ));
        }
        if item.kind == ItemKind::Issue && item.state == ItemState::Open {
            let rows = [
                ("Close as not planned", "not_planned"),
                ("Close as duplicate", "duplicate"),
            ]
            .into_iter()
            .enumerate()
            .map(|(index, (text, reason))| {
                let subject = item.clone();
                self.menu_row(
                    ("close-as-row", index),
                    false,
                    text,
                    cx,
                    move |this, _, _| {
                        let item = subject.clone();
                        let question = format!("{text}: {}?", item.reference());
                        this.confirm(
                            "Close",
                            question,
                            "Close",
                            move |this: &mut Self, cx: &mut Context<Self>| {
                                let (item, id) = (item.clone(), item.id.clone());
                                let repo = item.repo.clone();
                                this.write(
                                    cx,
                                    "Closed.",
                                    move |c| c.close_as(&item, reason),
                                    move |this, cx| {
                                        this.repo_items_changed(&repo, cx);
                                        this.load_detail(&id, true, cx);
                                        this.refresh(false, cx);
                                    },
                                );
                            },
                        );
                    },
                )
            })
            .collect();
            actions = actions.child(self.drop_down("close-as", Btn::new("Close as…"), rows, cx));
        }
        actions = actions.child(div().flex_1());
        let mine = self
            .store
            .viewer
            .as_ref()
            .is_some_and(|v| v.login == item.author);
        if item.kind == ItemKind::PullRequest && item.state == ItemState::Open {
            let pending = self.drafts.get(&item.id).map_or(0, |d| d.comments.len());
            let text = if pending > 0 {
                format!("Submit review ({pending})")
            } else {
                "Review changes".into()
            };
            let subject = item.clone();
            actions = actions.child(self.button(
                "review",
                Btn::new(text).on(pending > 0),
                cx,
                move |this, window, cx| {
                    let verdict = if mine {
                        Verdict::Comment
                    } else {
                        Verdict::Approve
                    };
                    this.open_review(subject.clone(), verdict, window, cx);
                },
            ));
        }
        let subject = item.clone();
        actions = actions.child(self.button(
            "comment",
            Btn::new("Comment").primary().busy(self.writing),
            cx,
            move |this, window, cx| this.post_comment(subject.clone(), window, cx),
        ));
        panel()
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(6.))
                    .child(modes)
                    .child(div().flex_1())
                    .children(formats),
            )
            .child(body)
            .child(actions)
            .into_any_element()
    }

    pub(super) fn conversation_tab(
        &mut self,
        detail: &ItemDetail,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let mut rows: Vec<AnyElement> = vec![self.people_card(detail, cx).into_any_element()];
        rows.push(self.planning_card(detail, cx).into_any_element());
        if !detail.checks.is_empty() {
            rows.push(self.checks_card(detail, cx).into_any_element());
        }
        let shown = self.settings.conversation_filter;
        let choice = self.segments(
            "conversation-filter",
            &[(0u8, "Everything"), (1, "Comments"), (2, "Activity")],
            shown,
            cx,
            |this, shown, _, _| {
                this.settings.conversation_filter = shown;
                this.save_settings();
            },
        );
        rows.push(
            div()
                .flex()
                .flex_none()
                .items_center()
                .gap(px(8.))
                .child(muted(Self::summary(detail)).flex_1().min_w_0())
                .child(choice)
                .into_any_element(),
        );
        rows.push(
            self.comment_card(&detail.opening, true, cx)
                .into_any_element(),
        );
        if detail.truncated {
            let id = detail.item.id.clone();
            rows.push(
                self.button(
                    "earlier",
                    Btn::new("Load older history"),
                    cx,
                    move |this, _, cx| this.load_deeper(&id, |d| d.timeline_pages += 1, cx),
                )
                .into_any_element(),
            );
        }
        if detail.unloaded_threads > 0 {
            let id = detail.item.id.clone();
            let text = format!(
                "Load older code threads ({} not loaded)",
                detail.unloaded_threads
            );
            rows.push(
                self.button("earlier-threads", Btn::new(text), cx, move |this, _, cx| {
                    this.load_deeper(&id, |d| d.thread_pages += 1, cx)
                })
                .into_any_element(),
            );
        }
        let mut timeline = detail.timeline.iter().enumerate().peekable();
        let mut history = div()
            .relative()
            .flex()
            .flex_col()
            .flex_none()
            .min_w_0()
            .child(
                div()
                    .absolute()
                    .left(px(22.))
                    .top_0()
                    .bottom_0()
                    .w(px(2.))
                    .bg(rgba(th().line_2)),
            );
        let mut has_history = false;
        while let Some((index, entry)) = timeline.next() {
            let talk = matches!(entry, Entry::Comment(_) | Entry::Thread(_));
            if (shown == 1 && !talk) || (shown == 2 && talk) {
                continue;
            }
            let row = match entry {
                Entry::Comment(comment) => {
                    let mut group = div().flex().flex_col().flex_none().gap(px(8.));
                    group = group.child(self.comment_card(comment, false, cx));
                    for thread in &comment.threads {
                        group = group.child(
                            div()
                                .pl(px(24.))
                                .child(self.thread_card(thread, true, window, cx)),
                        );
                    }
                    group.into_any_element()
                }
                Entry::Thread(thread) => self
                    .thread_card(thread, true, window, cx)
                    .into_any_element(),
                Entry::Commit(commit) => self.commit_line(index, commit, cx),
                Entry::Event(event) => {
                    let mut labels: Vec<_> = event.label.iter().collect();
                    while let Some((_, Entry::Event(next))) = timeline.peek() {
                        if !same_label_batch(event, next) {
                            break;
                        }
                        labels.extend(next.label.iter());
                        timeline.next();
                    }
                    self.activity_event(index, event, &labels, cx)
                }
            };
            has_history = true;
            let block = div().relative().flex_none().min_w_0();
            history = history.child(match entry {
                Entry::Event(_) => block.pl(px(10.)).child(row),
                Entry::Commit(_) => block.pl(px(6.)).py(px(5.)).child(row),
                _ => block.py(px(5.)).child(row),
            });
        }
        if has_history {
            rows.push(history.into_any_element());
        }
        rows.push(self.composer(detail, cx));
        div()
            .id(SharedString::from(format!(
                "conversation:{}:{shown}",
                detail.item.id
            )))
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .gap(px(10.))
            .p(px(14.))
            .overflow_y_scroll()
            .children(rows)
            .into_any_element()
    }
}

fn same_label_batch(first: &crate::model::Event, next: &crate::model::Event) -> bool {
    first.label.is_some()
        && next.label.is_some()
        && first.kind == next.kind
        && first.actor == next.actor
        && first
            .date
            .zip(next.date)
            .is_some_and(|(a, b)| (b - a).num_seconds().abs() < 60)
}

#[cfg(test)]
mod timeline_tests {
    use super::same_label_batch;
    use crate::model::Label;
    #[test]
    fn group_only_related_label_changes() {
        let first = crate::model::Event {
            id: "1".into(),
            kind: "LabeledEvent".into(),
            actor: "alex".into(),
            label: Some(Label::default()),
            date: Some(chrono::Utc::now()),
            text: String::new(),
            url: String::new(),
        };
        let mut next = first.clone();
        assert!(same_label_batch(&first, &next));
        next.actor = "kim".into();
        assert!(!same_label_batch(&first, &next));
        next = first.clone();
        next.kind = "UnlabeledEvent".into();
        assert!(!same_label_batch(&first, &next));
        next = first.clone();
        next.date = first.date.map(|d| d + chrono::Duration::minutes(1));
        assert!(!same_label_batch(&first, &next));
    }
}
