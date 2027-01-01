//! The dialogs: merging, new pull requests, issues and releases, running a workflow, and the rest.

use super::controls::*;
use super::conversation::markdown;
use super::theme::th;
use crate::app::state::{Load, RepoTab, Route};
use crate::app::Main;
use crate::dispatch;
use crate::model::*;
use gpui_kit::component::input::{Input, InputEvent, InputState, Textarea, TextareaState};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::collections::HashMap;
use std::rc::Rc;

type Line = Entity<InputState>;
type Area = Entity<TextareaState>;
type Action = Rc<dyn Fn(&mut Main, &mut Context<Main>)>;

/// What the edit dialog is rewriting.
#[derive(Clone)]
pub enum EditTarget {
    Body(Box<WorkItem>),
    Comment(CommentKind, String),
}

pub struct Sheet {
    pub error: Option<String>,
    kind: Kind,
    /// Tells a late answer for a dialog that was closed from one for this dialog.
    serial: u64,
    _watch: Vec<Subscription>,
}

enum Kind {
    Report(super::tools::Report),
    Merge {
        item: WorkItem,
        auto: bool,
        method: MergeMethod,
        message: Load<()>,
        headline: Line,
        body: Area,
    },
    Pull {
        repo: Option<String>,
        base: String,
        head: String,
        title: Line,
        body: Area,
        draft: bool,
        preview: bool,
        comparison: Load<Comparison>,
        suggested: (String, String),
        draft_key: String,
    },
    Issue {
        repo: String,
        title: Line,
        body: Area,
        labels: Vec<String>,
        assignees: Vec<String>,
        milestone: Option<i64>,
        /// The template picked, by its place in the form.
        template: Option<usize>,
    },
    Form(super::form::Form),
    Edit {
        target: EditTarget,
        body: Area,
    },
    Release {
        repo: String,
        tag: Line,
        target: Line,
        name: Line,
        body: Area,
        prerelease: bool,
        latest: bool,
    },
    Dispatch {
        repo: String,
        workflow: Workflow,
        branch: Line,
        inputs: Load<Vec<dispatch::Input>>,
        fields: Vec<Line>,
    },
    Manage {
        list: ManagedList,
        item: WorkItem,
        before: Vec<String>,
        chosen: Vec<String>,
        search: Line,
        choices: Load<Vec<Choice>>,
    },
    Rename {
        item: WorkItem,
        title: Line,
    },
    Collaborator {
        repo: String,
        login: Line,
        permission: &'static str,
    },
    Review {
        item: WorkItem,
        verdict: Verdict,
        body: Area,
    },
    Confirm {
        title: String,
        text: String,
        button: String,
        action: Action,
    },
}

fn line(hint: &'static str, value: &str, window: &mut Window, cx: &mut Context<Main>) -> Line {
    let value = value.to_string();
    cx.new(|cx| {
        let mut state = InputState::new(window, cx).placeholder(hint);
        state.set_value(value, window, cx);
        state
    })
}

fn area(hint: &'static str, window: &mut Window, cx: &mut Context<Main>) -> Area {
    cx.new(|cx| TextareaState::new(window, cx).placeholder(hint))
}

fn value(field: &Line, cx: &App) -> String {
    field.read(cx).value().trim().to_string()
}

fn words(field: &Area, cx: &App) -> String {
    field.read(cx).value().trim().to_string()
}

fn toggle(chosen: &mut Vec<String>, name: &str) {
    match chosen.iter().position(|c| c == name) {
        Some(at) => {
            chosen.remove(at);
        }
        None => chosen.push(name.into()),
    }
}

fn field(name: &str, control: impl IntoElement) -> Div {
    div()
        .flex()
        .flex_col()
        .gap(px(4.))
        .child(faint(name.to_string()))
        .child(control)
}

impl Main {
    pub(super) fn report(&mut self, r: super::tools::Report, cx: &mut Context<Self>) {
        self.show_sheet(Kind::Report(r), vec![], cx);
    }
    fn show_sheet(&mut self, kind: Kind, watch: Vec<Subscription>, cx: &mut Context<Self>) -> u64 {
        self.sheet_serial += 1;
        self.menu = None;
        self.quick = None;
        self.sheet = Some(Sheet {
            error: None,
            kind,
            serial: self.sheet_serial,
            _watch: watch,
        });
        cx.notify();
        self.sheet_serial
    }

    fn sheet_kind(&mut self, serial: u64) -> Option<&mut Kind> {
        self.sheet
            .as_mut()
            .filter(|s| s.serial == serial)
            .map(|s| &mut s.kind)
    }

    pub(super) fn sheet_failed(&mut self, message: impl Into<String>) {
        if let Some(sheet) = &mut self.sheet {
            sheet.error = Some(message.into());
        }
    }

    /// Asks before something that others will see, or that can't be taken back.
    pub(super) fn confirm(
        &mut self,
        title: impl Into<String>,
        text: impl Into<String>,
        button: impl Into<String>,
        action: impl Fn(&mut Self, &mut Context<Self>) + 'static,
    ) {
        self.sheet_serial += 1;
        self.menu = None;
        self.sheet = Some(Sheet {
            error: None,
            kind: Kind::Confirm {
                title: title.into(),
                text: text.into(),
                button: button.into(),
                action: Rc::new(action),
            },
            serial: self.sheet_serial,
            _watch: Vec::new(),
        });
    }

    // Opening

    pub(super) fn open_merge(
        &mut self,
        item: WorkItem,
        auto: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let preferred = self.settings.merge_method;
        let Some(&method) = item
            .merge_methods
            .iter()
            .find(|m| **m == preferred)
            .or(item.merge_methods.first())
            .or(auto.then_some(&MergeMethod::Merge))
        else {
            return;
        };
        let headline = line("Commit title", "", window, cx);
        let body = area("Commit message", window, cx);
        let message = Load::default();
        let serial = self.show_sheet(
            Kind::Merge {
                item,
                auto,
                method,
                message,
                headline,
                body,
            },
            Vec::new(),
            cx,
        );
        self.load_merge_message(serial, window, cx);
    }

    /// The commit message GitHub would write for the chosen method.
    fn load_merge_message(&mut self, serial: u64, window: &mut Window, cx: &mut Context<Self>) {
        // Demo mode has nobody to ask.
        let demo = self.demo;
        let Some(Kind::Merge {
            item,
            method,
            message,
            ..
        }) = self.sheet_kind(serial)
        else {
            return;
        };
        if *method == MergeMethod::Rebase || demo {
            return;
        }
        message.loading = true;
        let (item, method) = (item.clone(), *method);
        let handle = window.window_handle();
        self.fetch(
            cx,
            move |c| c.merge_message(&item, method),
            move |this, result, cx| {
                let Some(Kind::Merge {
                    method: now,
                    message,
                    headline,
                    body,
                    ..
                }) = this.sheet_kind(serial)
                else {
                    return;
                };
                if *now != method {
                    return;
                }
                message.loading = false;
                match result {
                    Ok((title, text)) => {
                        let (headline, body) = (headline.clone(), body.clone());
                        cx.defer(move |cx| {
                            let _ = handle.update(cx, |_, window, cx| {
                                super::set_text(&headline, &title, window, cx);
                                super::set_area(&body, &text, window, cx);
                            });
                        });
                    }
                    Err(error) => this.sheet_failed(error),
                }
            },
        );
    }

    pub(super) fn open_new_pull_request(
        &mut self,
        repo: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let repo = repo.or_else(|| match &self.location.selection {
            crate::app::state::Selection::Repo(name) => Some(name.clone()),
            _ => None,
        });
        let title = line("Title", "", window, cx);
        let body = area("Description (Markdown)", window, cx);
        self.show_sheet(
            Kind::Pull {
                repo: None,
                base: String::new(),
                head: String::new(),
                title,
                body,
                draft: false,
                preview: false,
                comparison: Load::default(),
                suggested: Default::default(),
                draft_key: String::new(),
            },
            Vec::new(),
            cx,
        );
        if let Some(repo) = repo.filter(|name| self.store.can_push(name)) {
            self.pick_repo(repo, cx);
        }
    }

    /// The new pull request dialog with both branches already chosen.
    pub(super) fn open_pull_between(
        &mut self,
        repo: String,
        from: String,
        with: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.open_new_pull_request(Some(repo), window, cx);
        if let Some(Sheet {
            kind: Kind::Pull { base, head, .. },
            ..
        }) = &mut self.sheet
        {
            (*base, *head) = (from, with);
        }
        self.compare_branches(cx);
    }

    pub(super) fn sheet_form(&mut self) -> Option<&mut super::form::Form> {
        match &mut self.sheet {
            Some(Sheet {
                kind: Kind::Form(form),
                ..
            }) => Some(form),
            _ => None,
        }
    }

    fn save_description(&mut self, key: String, mut title: String, mut body: String) {
        if let Some(Sheet {
            kind: Kind::Pull { suggested, .. },
            ..
        }) = &self.sheet
        {
            if title == suggested.0 {
                title.clear()
            }
            if body == suggested.1 {
                body.clear()
            }
        }
        self.save_note(key, title, body);
    }
    fn watch_description(&mut self, key: String, window: &mut Window, cx: &mut Context<Self>) {
        let Some(sheet) = &mut self.sheet else { return };
        let (title, body) = match &sheet.kind {
            Kind::Pull { title, body, .. } | Kind::Issue { title, body, .. } => {
                (title.clone(), body.clone())
            }
            _ => return,
        };
        sheet._watch.clear();
        let (a, b) = self
            .store
            .personal
            .notes
            .get(&key)
            .cloned()
            .unwrap_or_default();
        super::set_text(&title, &a, window, cx);
        super::set_area(&body, &b, window, cx);
        let body2 = body.clone();
        let key2 = key.clone();
        sheet._watch.push(cx.observe(&title, move |this, t, cx| {
            this.save_description(
                key2.clone(),
                t.read(cx).value().to_string(),
                body2.read(cx).value().to_string(),
            )
        }));
        sheet._watch.push(cx.observe(&body, move |this, b, cx| {
            this.save_description(
                key.clone(),
                title.read(cx).value().to_string(),
                b.read(cx).value().to_string(),
            )
        }));
    }
    fn pick_repo(&mut self, name: String, cx: &mut Context<Self>) {
        let default = self
            .store
            .repo_or_stub(&name)
            .default_branch
            .unwrap_or_default();
        if let Some(Sheet {
            kind:
                Kind::Pull {
                    repo,
                    base,
                    head,
                    comparison,
                    ..
                },
            ..
        }) = &mut self.sheet
        {
            *repo = Some(name.clone());
            *base = default;
            head.clear();
            *comparison = Load::default();
        }

        self.load_branches(&name, cx);
        // Branches that are already known are offered at once.
        self.branches_arrived(&name, cx);
    }

    /// The branches of the repository the dialog is on have been read.
    pub(crate) fn branches_arrived(&mut self, name: &str, cx: &mut Context<Self>) {
        let Some(branches) = self
            .store
            .repo
            .get(name)
            .and_then(|r| r.branches.value.as_ref())
        else {
            return;
        };
        let Some(Sheet {
            kind: Kind::Pull {
                repo, base, head, ..
            },
            ..
        }) = &mut self.sheet
        else {
            return;
        };
        if repo.as_deref() != Some(name) {
            return;
        }
        if base.is_empty() {
            *base = branches
                .iter()
                .find(|b| b.name == "main" || b.name == "master")
                .map(|b| b.name.clone())
                .unwrap_or_default();
        }
        if head.is_empty() {
            *head = branches
                .iter()
                .find(|b| b.name != *base)
                .map(|b| b.name.clone())
                .unwrap_or_default();
        }
        self.compare_branches(cx);
    }

    fn compare_branches(&mut self, cx: &mut Context<Self>) {
        let Some(Sheet {
            kind:
                Kind::Pull {
                    repo: Some(repo),
                    base,
                    head,
                    comparison,
                    ..
                },
            serial,
            ..
        }) = &mut self.sheet
        else {
            return;
        };
        if base.is_empty() || head.is_empty() || base == head {
            *comparison = Load::default();
            return;
        }
        *comparison = Load {
            value: None,
            loading: true,
            error: None,
        };
        if self.demo {
            comparison.finish(Ok(crate::demo::comparison()));
            return;
        }
        let (serial, repo, base, head) = (*serial, repo.clone(), base.clone(), head.clone());
        let asked = (base.clone(), head.clone(), repo.clone());
        self.fetch(
            cx,
            move |c| {
                let comparison = c.compare(&base, &head, &repo)?;
                Ok((comparison, c.pull_template(&repo)))
            },
            move |this, result, cx| {
                let Some(Kind::Pull {
                    repo: Some(current),
                    base,
                    head,
                    comparison,
                    title,
                    body,
                    suggested,
                    ..
                }) = this.sheet_kind(serial)
                else {
                    return;
                };
                if *current != asked.2
                    || (base.as_str(), head.as_str()) != (asked.0.as_str(), asked.1.as_str())
                {
                    return;
                }
                // A title and description are suggested only over what was suggested before.
                if let Ok(found) = &result {
                    let mut next = found.0.suggestion(head);
                    if let Some(template) = &found.1 {
                        next.1 = template.clone();
                    }
                    let (title, body) = (title.clone(), body.clone());
                    let previous = std::mem::replace(suggested, next.clone());
                    let handle = cx.active_window();
                    cx.defer(move |cx| {
                        let Some(handle) = handle else { return };
                        let _ = handle.update(cx, |_, window, cx| {
                            if value(&title, cx) == previous.0.trim() {
                                super::set_text(&title, &next.0, window, cx);
                            }
                            if words(&body, cx) == previous.1.trim() {
                                super::set_area(&body, &next.1, window, cx);
                            }
                        });
                    });
                }
                comparison.finish(result.map(|v| v.0));
            },
        );
    }

    pub(super) fn open_new_issue(
        &mut self,
        repo: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self
            .store
            .repo_named(&repo)
            .is_some_and(|r| !r.can_open_issue())
        {
            return self.toast("You can’t create issues in this repository.", cx);
        }
        let title = line("Title", "", window, cx);
        let body = area("Description (Markdown)", window, cx);
        let key = format!("issue:{repo}");
        self.load_issue_form(&repo, cx);
        self.show_sheet(
            Kind::Issue {
                repo,
                title,
                body,
                labels: Vec::new(),
                assignees: Vec::new(),
                milestone: None,
                template: None,
            },
            Vec::new(),
            cx,
        );
        self.watch_description(key, window, cx);
    }

    /// The labels, people, milestones and templates a new issue can take.
    fn load_issue_form(&mut self, repo: &str, cx: &mut Context<Self>) {
        let entry = self.store.issue_forms.entry(repo.to_string()).or_default();
        if self.demo {
            entry.finish(Ok(crate::demo::issue_form()));
            return;
        }
        if entry.loading {
            return;
        }
        // Read again each time: labels and milestones change.
        entry.loading = true;
        let (key, repo) = (repo.to_string(), repo.to_string());
        self.fetch(
            cx,
            move |c| c.issue_form(&repo),
            move |this, result, _| {
                this.store
                    .issue_forms
                    .entry(key)
                    .or_default()
                    .finish(result)
            },
        );
    }

    pub(super) fn open_edit(
        &mut self,
        target: EditTarget,
        text: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let body = area("Markdown", window, cx);
        super::set_area(&body, text, window, cx);
        self.show_sheet(Kind::Edit { target, body }, Vec::new(), cx);
    }

    pub(super) fn open_new_release(
        &mut self,
        repo: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let latest = self
            .store
            .repo
            .get(&repo)
            .and_then(|r| r.releases.value.as_ref())
            .and_then(|r| r.first());
        let next = latest
            .and_then(|r| tag_after(&r.tag_name))
            .unwrap_or_default();
        let branch = self
            .store
            .repo_or_stub(&repo)
            .default_branch
            .unwrap_or_else(|| "main".into());
        let tag = line("v1.0.0", &next, window, cx);
        let target = line("Branch or commit", &branch, window, cx);
        let name = line("Release title", "", window, cx);
        let body = area("Release notes (Markdown)", window, cx);
        self.show_sheet(
            Kind::Release {
                repo,
                tag,
                target,
                name,
                body,
                prerelease: false,
                latest: true,
            },
            Vec::new(),
            cx,
        );
    }

    pub(super) fn open_dispatch(
        &mut self,
        repo: String,
        workflow: Workflow,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let default = self
            .store
            .repo_or_stub(&repo)
            .default_branch
            .unwrap_or_else(|| "main".into());
        let branch = line("Branch", &default, window, cx);
        let inputs = Load {
            value: None,
            loading: true,
            error: None,
        };
        let path = workflow.path.clone();
        let serial = self.show_sheet(
            Kind::Dispatch {
                repo: repo.clone(),
                workflow,
                branch,
                inputs,
                fields: Vec::new(),
            },
            Vec::new(),
            cx,
        );
        if self.demo {
            if let Some(Kind::Dispatch { inputs, fields, .. }) = self.sheet_kind(serial) {
                let found = dispatch::inputs(crate::demo::WORKFLOW).unwrap_or_default();
                *fields = found
                    .iter()
                    .map(|i| line("", &i.default, window, cx))
                    .collect();
                inputs.finish(Ok(found));
            }
            return;
        }
        let handle = window.window_handle();
        self.fetch(cx, move |c| c.workflow_source(&path, &repo, &default), move |_, result, cx| {
            // The fields are made where there is a window to make them in.
            let this = cx.entity();
            cx.defer({
                move |cx| {
                    let _ = handle.update(cx, |_, window, cx| {
                        this.update(cx, |this, cx| {
                            let Some(Kind::Dispatch { inputs, fields, .. }) = this.sheet_kind(serial) else { return };
                            inputs.finish(result.and_then(|yaml| {
                                dispatch::inputs(&yaml)
                                    .ok_or_else(|| "This workflow can’t be run by hand: it has no workflow_dispatch.".into())
                            }));
                            *fields = inputs
                                .value
                                .iter()
                                .flatten()
                                .map(|input| line("", &input.default, window, cx))
                                .collect();
                            cx.notify();
                        });
                    });
                }
            });
        });
    }

    pub(super) fn open_manage(
        &mut self,
        list: ManagedList,
        item: WorkItem,
        selected: Vec<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let search = line("Search", "", window, cx);
        let watch = cx.subscribe(&search, |this, state, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) && state.read(cx).value().len() != 1 {
                this.load_choices(cx);
            }
        });
        self.show_sheet(
            Kind::Manage {
                list,
                item,
                before: selected.clone(),
                chosen: selected,
                search,
                choices: Load::default(),
            },
            vec![watch],
            cx,
        );
        self.load_choices(cx);
    }

    fn load_choices(&mut self, cx: &mut Context<Self>) {
        let Some(Sheet {
            kind:
                Kind::Manage {
                    list,
                    item,
                    search,
                    choices,
                    ..
                },
            serial,
            ..
        }) = &mut self.sheet
        else {
            return;
        };
        choices.loading = true;
        let (serial, list, item, text) = (
            *serial,
            *list,
            item.clone(),
            search.read(cx).value().to_string(),
        );
        if self.demo {
            choices.finish(Ok(crate::demo::choices(list)));
            return;
        }
        let asked = text.clone();
        self.fetch(
            cx,
            move |c| c.choices(list, &item, &text),
            move |this, result, cx| {
                let Some(Kind::Manage {
                    search, choices, ..
                }) = this.sheet_kind(serial)
                else {
                    return;
                };
                if search.read(cx).value().as_ref() == asked {
                    choices.finish(result);
                }
            },
        );
    }

    pub(super) fn open_rename(
        &mut self,
        item: WorkItem,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let title = line("Title", &item.title, window, cx);
        self.show_sheet(Kind::Rename { item, title }, Vec::new(), cx);
    }

    pub(super) fn open_collaborator(
        &mut self,
        repo: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let login = line("GitHub username", "", window, cx);
        login.update(cx, |f, cx| f.focus(window, cx));
        self.show_sheet(
            Kind::Collaborator {
                repo,
                login,
                permission: "push",
            },
            Vec::new(),
            cx,
        );
    }

    pub(super) fn open_review(
        &mut self,
        item: WorkItem,
        verdict: Verdict,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let body = area("Leave a review comment (Markdown)", window, cx);
        let written = self.fields.comment.read(cx).value().to_string();
        super::set_area(&body, &written, window, cx);
        self.show_sheet(
            Kind::Review {
                item,
                verdict,
                body,
            },
            Vec::new(),
            cx,
        );
    }

    pub(super) fn open_form(&mut self, form: super::form::Form, cx: &mut Context<Self>) {
        self.show_sheet(Kind::Form(form), Vec::new(), cx);
    }

    pub(super) fn pick_answer(&mut self, serial: u64, field: usize, value: String) {
        if let Some(Kind::Form(form)) = self.sheet_kind(serial) {
            form.choose(field, value);
        }
    }

    // Doing

    fn submit_sheet(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(sheet) = &mut self.sheet else { return };
        sheet.error = None;
        match &sheet.kind {
            Kind::Report(_) => self.sheet = None,
            Kind::Form(form) => {
                let (answers, submit) = (form.answers(cx), form.submit.clone());
                submit(self, answers, cx);
            }
            Kind::Merge {
                item,
                auto,
                method,
                message,
                headline,
                body,
            } => {
                if message.loading {
                    return;
                }
                let (item, auto, method) = (item.clone(), *auto, *method);
                let text =
                    (method != MergeMethod::Rebase).then(|| (value(headline, cx), words(body, cx)));
                self.settings.merge_method = method;
                if !self.demo {
                    crate::persist::save_settings(&self.settings);
                }
                let id = item.id.clone();
                let repo = item.repo.clone();
                let done = if auto {
                    "Auto-merge enabled."
                } else {
                    "Pull request merged."
                };
                self.write(
                    cx,
                    done,
                    move |c| {
                        if auto {
                            c.enable_auto_merge(&item, method, text.as_ref())
                        } else {
                            c.merge(&item, method, text.as_ref())
                        }
                    },
                    move |this, cx| {
                        if !auto {
                            this.repo_items_changed(&repo, cx);
                        }
                        this.load_detail(&id, true, cx);
                        this.refresh(false, cx);
                    },
                );
            }
            Kind::Pull {
                repo,
                base,
                head,
                title,
                body,
                draft,
                ..
            } => {
                let title = value(title, cx);
                let (Some(repo), false) = (
                    repo.clone(),
                    title.is_empty() || base == head || base.is_empty(),
                ) else {
                    return self.sheet_failed(
                        "Pick a repository and two different branches, and give it a title.",
                    );
                };
                let (base, head, body, draft) =
                    (base.clone(), head.clone(), words(body, cx), *draft);
                if self.demo {
                    return self.toast("Changes are turned off in demo mode.", cx);
                }
                if self.writing {
                    return;
                }
                let key = format!("pull:{repo}:{base}:{head}");
                self.writing = true;
                self.fetch(
                    cx,
                    move |c| c.create_pull_request(&repo, &title, &head, &base, &body, draft),
                    move |this, result, cx| {
                        this.writing = false;
                        match result {
                            Ok(item) => {
                                this.sheet = None;
                                this.save_note(key, String::new(), String::new());
                                this.toast("Pull request created.", cx);
                                this.repo_items_changed(&item.repo, cx);
                                this.open(Route::Item(Box::new(item)), cx);
                                this.refresh(false, cx);
                            }
                            Err(message) => this.sheet_failed(message),
                        }
                    },
                );
            }
            Kind::Issue {
                repo,
                title,
                body,
                labels,
                assignees,
                milestone,
                ..
            } => {
                let repo = repo.clone();
                let issue = NewIssue {
                    title: value(title, cx),
                    body: words(body, cx),
                    labels: labels.clone(),
                    assignees: assignees.clone(),
                    milestone: *milestone,
                };
                if issue.title.is_empty() {
                    return self.sheet_failed("Give the issue a title.");
                }
                let name = repo.clone();
                self.write(
                    cx,
                    "Issue created.",
                    move |c| c.create_issue(&repo, &issue),
                    move |this, cx| {
                        this.save_note(format!("issue:{name}"), String::new(), String::new());
                        this.repo_items_changed(&name, cx);
                        this.refresh(false, cx);
                    },
                );
            }
            Kind::Edit { target, body } => {
                let (target, text) = (target.clone(), words(body, cx));
                if text.is_empty() && matches!(target, EditTarget::Comment(..)) {
                    return self.sheet_failed("A comment can’t be empty.");
                }
                let id = self.diff.item.clone();
                self.write(
                    cx,
                    "Saved.",
                    move |c| match &target {
                        EditTarget::Body(item) => c.set_body(item, &text),
                        EditTarget::Comment(kind, comment) => c.edit_comment(*kind, comment, &text),
                    },
                    move |this, cx| this.load_detail(&id, true, cx),
                );
            }
            Kind::Release {
                repo,
                tag,
                target,
                name,
                body,
                prerelease,
                latest,
            } => {
                let tag = value(tag, cx);
                if !is_valid_tag(&tag) {
                    return self.sheet_failed("That is not a valid tag name.");
                }
                let repo = repo.clone();
                let release = NewRelease {
                    tag_name: tag,
                    target_commitish: value(target, cx),
                    name: value(name, cx),
                    body: words(body, cx),
                    // It is saved as a draft, and published from the list once it has been looked over.
                    draft: true,
                    prerelease: *prerelease,
                    make_latest: (*latest && !*prerelease).to_string(),
                };
                let name = repo.clone();
                self.write(
                    cx,
                    "Draft release saved.",
                    move |c| c.create_release(&release, &repo).map(drop),
                    move |this, cx| this.load_repo_tab(&name, true, cx),
                );
            }
            Kind::Dispatch {
                repo,
                workflow,
                branch,
                inputs,
                fields,
            } => {
                let Some(inputs) = &inputs.value else { return };
                let branch = value(branch, cx);
                let mut values = HashMap::new();
                for (input, state) in inputs.iter().zip(fields) {
                    let text = value(state, cx);
                    if input.required && text.is_empty() {
                        let message = format!("“{}” is required.", input.name);
                        return self.sheet_failed(message);
                    }
                    if !text.is_empty() {
                        values.insert(input.name.clone(), text);
                    }
                }
                let (repo, id) = (repo.clone(), workflow.id);
                let name = repo.clone();
                let since = chrono::Utc::now();
                self.write(
                    cx,
                    "Workflow started.",
                    move |c| c.dispatch(id, &repo, &branch, &values),
                    move |this, cx| {
                        let repo = name.clone();
                        this.fetch(
                            cx,
                            move |c| Ok(c.started_run(id, &repo, since)),
                            move |this, result, cx| {
                                this.load_repo_tab(&name, true, cx);
                                if let Ok(Some(run)) = result {
                                    this.open(Route::Run(Box::new(run)), cx);
                                }
                            },
                        );
                    },
                );
            }
            Kind::Manage {
                list,
                item,
                before,
                chosen,
                ..
            } => {
                let added: Vec<String> = chosen
                    .iter()
                    .filter(|c| !before.contains(c))
                    .cloned()
                    .collect();
                let removed: Vec<String> = before
                    .iter()
                    .filter(|b| !chosen.contains(b))
                    .cloned()
                    .collect();
                if added.is_empty() && removed.is_empty() {
                    self.sheet = None;
                    return;
                }
                let (list, item) = (*list, item.clone());
                let id = item.id.clone();
                self.write(
                    cx,
                    "Saved.",
                    move |c| c.change_list(list, &item, &added, &removed),
                    move |this, cx| this.load_detail(&id, true, cx),
                );
            }
            Kind::Rename { item, title } => {
                let (item, title) = (item.clone(), value(title, cx));
                if title.is_empty() {
                    return self.sheet_failed("The title can’t be empty.");
                }
                let id = item.id.clone();
                self.write(
                    cx,
                    "Title changed.",
                    move |c| c.set_title(&item, &title),
                    move |this, cx| this.load_detail(&id, true, cx),
                );
            }
            Kind::Collaborator {
                repo,
                login,
                permission,
            } => {
                let (repo, permission) = (repo.clone(), *permission);
                let login = value(login, cx).trim_start_matches('@').to_string();
                // It goes into the address, so nothing but what a username can hold.
                if login.is_empty() || !login.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
                {
                    return self.sheet_failed("Type a GitHub username, not a name or an email.");
                }
                self.write(
                    cx,
                    "Done. They get an invitation to accept, unless they already had access.",
                    move |c| c.add_collaborator(&repo, &login, permission),
                    |_, _| {},
                );
            }
            Kind::Review {
                item,
                verdict,
                body,
            } => {
                let (item, verdict, text) = (item.clone(), *verdict, words(body, cx));
                let draft = self.drafts.get(&item.id).cloned().unwrap_or_default();
                if verdict != Verdict::Approve && text.is_empty() && draft.comments.is_empty() {
                    return self.sheet_failed("Write something, or add comments on lines first.");
                }
                let id = item.id.clone();
                let commit = draft.commit.clone().or_else(|| item.head_sha.clone());
                let handle = window.window_handle();
                self.write(
                    cx,
                    verdict.success(),
                    move |c| {
                        c.submit_review(&item, verdict, &text, &draft.comments, commit.as_deref())
                    },
                    move |this, cx| {
                        this.drafts.remove(&id);
                        this.save_drafts();
                        this.save_note(format!("comment:{id}"), String::new(), String::new());
                        if this.diff.item == id {
                            let field = this.fields.comment.clone();
                            cx.defer(move |cx| {
                                let _ = handle.update(cx, |_, window, cx| {
                                    super::set_area(&field, "", window, cx)
                                });
                            });
                        }
                        this.load_detail(&id, true, cx);
                        this.refresh(false, cx);
                    },
                );
            }
            Kind::Confirm { action, .. } => {
                let action = action.clone();
                self.sheet = None;
                action(self, cx);
            }
        }
    }

    // Drawing

    pub(super) fn sheet_window(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<AnyElement> {
        let t = th();
        if let Kind::Pull {
            repo: Some(repo),
            base,
            head,
            suggested,
            draft_key,
            ..
        } = &mut self.sheet.as_mut()?.kind
        {
            let key = format!("pull:{repo}:{base}:{head}");
            if !head.is_empty() && *draft_key != key {
                *draft_key = key.clone();
                *suggested = Default::default();
                self.watch_description(key, window, cx);
            }
        }
        let mut sheet = self.sheet.take()?;
        let serial = sheet.serial;
        let (head, body, button, danger) = self.sheet_content(&mut sheet.kind, serial, cx);
        let error = sheet.error.clone();
        let width = match &sheet.kind {
            Kind::Report(_) => 860.,
            Kind::Form(form) if form.tall => 860.,
            _ => 600.,
        };
        let is_report = matches!(sheet.kind, Kind::Report(_));
        self.sheet = Some(sheet);
        let cancel = self.button(
            "sheet-cancel",
            Btn::new("Cancel"),
            cx,
            |this, window, cx| {
                this.sheet = None;
                this.focus.focus(window, cx);
            },
        );
        let submit = Btn::new(button).busy(self.writing);
        let submit = if danger {
            submit.danger()
        } else {
            submit.primary()
        };
        let submit = self.button("sheet-submit", submit, cx, |this, window, cx| {
            this.submit_sheet(window, cx)
        });
        Some(
            div()
                .absolute()
                .top_0()
                .left_0()
                .size_full()
                .flex()
                .items_center()
                .justify_center()
                .bg(rgba(0x00000066))
                .occlude()
                .child(
                    card()
                        .w(px(width))
                        .max_h(relative(0.9))
                        .shadow_lg()
                        .child(div().px(px(18.)).pt(px(16.)).child(title(&head)))
                        .child(
                            div()
                                .id("sheet-body")
                                .flex()
                                .flex_col()
                                .min_h_0()
                                .gap(px(10.))
                                .px(px(18.))
                                .py(px(12.))
                                .overflow_y_scroll()
                                .children(body),
                        )
                        .children(error.map(|e| problem(&e).mx(px(18.))))
                        .child(
                            div()
                                .flex()
                                .flex_none()
                                .justify_end()
                                .gap(px(8.))
                                .px(px(18.))
                                .py(px(12.))
                                .border_t_1()
                                .border_color(rgba(t.line))
                                .when(!is_report, |d| d.child(cancel))
                                .child(submit),
                        ),
                )
                .into_any_element(),
        )
    }

    /// The heading, the fields, and what the button says.
    fn sheet_content(
        &mut self,
        kind: &mut Kind,
        serial: u64,
        cx: &mut Context<Self>,
    ) -> (String, Vec<AnyElement>, String, bool) {
        let t = th();
        let mut rows: Vec<AnyElement> = Vec::new();
        let mut danger = false;
        let (head, button): (String, String) = match kind {
            Kind::Report(report) => (self.report_content(report, &mut rows, cx), "Done".into()),
            Kind::Form(form) => {
                rows.extend(self.form_rows(form, serial, cx));
                danger = form.danger;
                (form.title.clone(), form.button.clone())
            }
            Kind::Merge {
                item,
                auto,
                method,
                message,
                headline,
                body,
            } => {
                rows.push(
                    muted(format!("{} — {}", item.reference(), item.title)).into_any_element(),
                );
                let methods = if item.merge_methods.is_empty() {
                    MergeMethod::ALL.to_vec()
                } else {
                    item.merge_methods.clone()
                };
                for (index, choice) in methods.into_iter().enumerate() {
                    let on = choice == *method;
                    rows.push(
                        self.pressable(("method", index), cx, move |this, window, cx| {
                            if let Some(Kind::Merge { method, .. }) = this.sheet_kind(serial) {
                                *method = choice;
                                this.load_merge_message(serial, window, cx);
                            }
                        })
                        .flex()
                        .gap(px(8.))
                        .p(px(8.))
                        .rounded(px(9.))
                        .border_1()
                        .border_color(if on {
                            rgb(t.accent).into()
                        } else {
                            Hsla::from(rgba(t.line))
                        })
                        .child(
                            div()
                                .w(px(14.))
                                .when(on, |d| d.child(icon("check", 14., t.text))),
                        )
                        .child(
                            div()
                                .flex_1()
                                .child(
                                    div()
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .child(choice.label()),
                                )
                                .child(faint(choice.explanation(item.commit_count))),
                        )
                        .into_any_element(),
                    );
                }
                if message.loading {
                    rows.push(busy().into_any_element());
                } else if *method != MergeMethod::Rebase {
                    rows.push(field("COMMIT TITLE", Input::new(headline)).into_any_element());
                    rows.push(
                        field("COMMIT MESSAGE", Textarea::new(body).h(px(110.))).into_any_element(),
                    );
                }
                if *auto {
                    ("Enable auto-merge".into(), "Enable auto-merge".into())
                } else {
                    ("Merge pull request".into(), method.button_title().into())
                }
            }
            Kind::Pull {
                repo,
                base,
                head,
                title,
                body,
                draft,
                preview,
                comparison,
                ..
            } => {
                let repos: Vec<String> = self
                    .store
                    .repos
                    .iter()
                    .filter(|r| r.can_push())
                    .take(100)
                    .map(|r| r.full_name.clone())
                    .collect();
                let repo_rows: Vec<AnyElement> = repos
                    .into_iter()
                    .enumerate()
                    .map(|(index, name)| {
                        let on = repo.as_deref() == Some(&name);
                        self.menu_row(
                            ("pr-repo-row", index),
                            on,
                            name.clone(),
                            cx,
                            move |this, _, cx| this.pick_repo(name.clone(), cx),
                        )
                    })
                    .collect();
                let chosen = repo.clone().unwrap_or_else(|| "Choose a repository".into());
                rows.push(
                    div()
                        .flex()
                        .child(self.drop_down(
                            "new-pr-repo",
                            Btn::new(chosen).icon("repo"),
                            repo_rows,
                            cx,
                        ))
                        .into_any_element(),
                );
                if let Some(name) = repo {
                    let load = self.store.repo.get(name.as_str()).map(|r| &r.branches);
                    let branches: Vec<String> = load
                        .and_then(|l| l.value.as_ref())
                        .map(|b| b.iter().map(|b| b.name.clone()).collect())
                        .unwrap_or_default();
                    if branches.is_empty() {
                        rows.push(match load.and_then(|l| l.error.clone()) {
                            Some(error) => problem(&error).into_any_element(),
                            None => busy().into_any_element(),
                        });
                    } else {
                        let mut pickers = div().flex().items_center().gap(px(8.));
                        for (menu, is_base, current) in [
                            ("pr-base", true, base.clone()),
                            ("pr-head", false, head.clone()),
                        ] {
                            let items: Vec<AnyElement> = branches
                                .iter()
                                .take(200)
                                .enumerate()
                                .map(|(index, branch)| {
                                    let chosen = branch.clone();
                                    self.menu_row(
                                        (menu, index),
                                        *branch == current,
                                        branch.clone(),
                                        cx,
                                        move |this, _, cx| {
                                            if let Some(Kind::Pull { base, head, .. }) =
                                                this.sheet_kind(serial)
                                            {
                                                *(if is_base { base } else { head }) =
                                                    chosen.clone();
                                            }
                                            this.compare_branches(cx);
                                        },
                                    )
                                })
                                .collect();
                            let text =
                                format!("{}: {current}", if is_base { "base" } else { "compare" });
                            pickers = pickers.child(self.drop_down(
                                menu,
                                Btn::new(text).icon("commit"),
                                items,
                                cx,
                            ));
                        }
                        rows.push(pickers.into_any_element());
                    }
                }
                if let Some(found) = &comparison.value {
                    let text = if found.ahead == 0 {
                        "There is nothing to merge between these branches.".to_string()
                    } else {
                        format!(
                            "{} commits, {} files changed, {} behind",
                            found.ahead, found.files, found.behind
                        )
                    };
                    rows.push(muted(text).into_any_element());
                    rows.extend(
                        found
                            .commits
                            .iter()
                            .take(8)
                            .map(|c| faint(format!("• {c}")).into_any_element()),
                    );
                } else if comparison.loading {
                    rows.push(busy().into_any_element());
                }
                if let Some(error) = &comparison.error {
                    rows.push(problem(error).into_any_element());
                }
                rows.push(field("TITLE", Input::new(title)).into_any_element());
                let mode = self.segments(
                    "pr-mode",
                    &[(false, "Write"), (true, "Preview")],
                    *preview,
                    cx,
                    move |this, on, _, _| {
                        if let Some(Kind::Pull { preview, .. }) = this.sheet_kind(serial) {
                            *preview = on;
                        }
                    },
                );
                rows.push(div().flex().child(mode).into_any_element());
                rows.push(if *preview {
                    markdown("pr-preview", &body.read(cx).value()).into_any_element()
                } else {
                    Textarea::new(body).h(px(130.)).into_any_element()
                });
                let is_draft = *draft;
                let toggle = self.button(
                    "pr-draft",
                    Btn::new("Create as draft").on(is_draft),
                    cx,
                    move |this, _, _| {
                        if let Some(Kind::Pull { draft, .. }) = this.sheet_kind(serial) {
                            *draft = !*draft;
                        }
                    },
                );
                rows.push(div().flex().child(toggle).into_any_element());
                (
                    "New pull request".into(),
                    if is_draft {
                        "Create draft".into()
                    } else {
                        "Create pull request".into()
                    },
                )
            }
            Kind::Issue {
                repo,
                title,
                body,
                labels,
                assignees,
                milestone,
                template,
            } => {
                let load = self.store.issue_forms.get(repo.as_str());
                let loading = load.is_some_and(|l| l.loading);
                let error = load.and_then(|l| l.error.clone());
                let form = load.and_then(|l| l.value.clone()).unwrap_or_default();
                let wrapped = || div().flex().flex_wrap().gap(px(6.));
                if !form.templates.is_empty() {
                    let mut row = wrapped();
                    for (index, found) in form.templates.iter().enumerate() {
                        let found = found.clone();
                        let button = Btn::new(found.name.clone()).on(*template == Some(index));
                        row = row.child(self.button(
                            ("template", index),
                            button,
                            cx,
                            move |this, window, cx| {
                                if let Some(Kind::Issue {
                                    title,
                                    body,
                                    labels,
                                    assignees,
                                    template,
                                    ..
                                }) = this.sheet_kind(serial)
                                {
                                    *template = Some(index);
                                    *labels = found.labels.clone();
                                    *assignees = found.assignees.clone();
                                    super::set_text(title, &found.title, window, cx);
                                    super::set_area(body, &found.body, window, cx);
                                }
                            },
                        ));
                    }
                    rows.push(field("TEMPLATE", row).into_any_element());
                }
                rows.push(field("TITLE", Input::new(title)).into_any_element());
                rows.push(field("DESCRIPTION", Textarea::new(body).h(px(160.))).into_any_element());
                if loading && form.labels.is_empty() && form.assignees.is_empty() {
                    rows.push(busy().into_any_element());
                }
                if let Some(error) = error {
                    rows.push(problem(&error).into_any_element());
                }
                if !form.labels.is_empty() {
                    let mut row = wrapped();
                    for (index, (name, color)) in form.labels.iter().enumerate() {
                        let (name, on) = (name.clone(), labels.contains(name));
                        let chip = label_chip(&name, color);
                        row = row.child(
                            self.pressable(("issue-label", index), cx, move |this, _, _| {
                                if let Some(Kind::Issue { labels, .. }) = this.sheet_kind(serial) {
                                    toggle(labels, &name);
                                }
                            })
                            .flex()
                            .items_center()
                            .gap(px(3.))
                            .when(on, |d| d.child(icon("check", 12., t.text)))
                            .child(chip),
                        );
                    }
                    rows.push(field("LABELS", row).into_any_element());
                }
                if !form.assignees.is_empty() {
                    let mut row = wrapped();
                    for (index, login) in form.assignees.iter().enumerate() {
                        let (login, on) = (login.clone(), assignees.contains(login));
                        row = row.child(self.button(
                            ("issue-assignee", index),
                            Btn::new(login.clone()).on(on),
                            cx,
                            move |this, _, _| {
                                if let Some(Kind::Issue { assignees, .. }) = this.sheet_kind(serial)
                                {
                                    toggle(assignees, &login);
                                }
                            },
                        ));
                    }
                    rows.push(field("ASSIGNEES", row).into_any_element());
                }
                if !form.milestones.is_empty() {
                    let mut row = wrapped();
                    for (index, (number, name)) in form.milestones.iter().enumerate() {
                        let (number, on) = (*number, *milestone == Some(*number));
                        row = row.child(self.button(
                            ("issue-milestone", index),
                            Btn::new(name.clone()).on(on),
                            cx,
                            move |this, _, _| {
                                if let Some(Kind::Issue { milestone, .. }) = this.sheet_kind(serial)
                                {
                                    *milestone = (!on).then_some(number);
                                }
                            },
                        ));
                    }
                    rows.push(field("MILESTONE", row).into_any_element());
                }
                (format!("New issue in {repo}"), "Create issue".into())
            }
            Kind::Release {
                repo,
                tag,
                target,
                name,
                body,
                prerelease,
                latest,
            } => {
                rows.push(field("TAG", Input::new(tag)).into_any_element());
                rows.push(field("TARGET", Input::new(target)).into_any_element());
                rows.push(field("TITLE", Input::new(name)).into_any_element());
                let generate = self.button("generate-notes", Btn::new("Generate release notes").icon("list"), cx, {
                    let (repo, tag, target) = (repo.clone(), tag.clone(), target.clone());
                    move |this, window, cx| {
                        let (repo, tag, target) = (repo.clone(), value(&tag, cx), value(&target, cx));
                        if this.demo {
                            return this.sheet_failed("Release notes come from GitHub, which demo mode does not call.");
                        }
                        let handle = window.window_handle();
                        this.fetch(cx, move |c| c.release_notes(&repo, &tag, &target), move |this, result, cx| {
                            let Some(Kind::Release { name, body, .. }) = this.sheet_kind(serial) else { return };
                            match result {
                                Ok((title, notes)) => {
                                    let (name, body) = (name.clone(), body.clone());
                                    cx.defer(move |cx| {
                                        let _ = handle.update(cx, |_, window, cx| {
                                            if value(&name, cx).is_empty() {
                                                super::set_text(&name, &title, window, cx);
                                            }
                                            super::set_area(&body, &notes, window, cx);
                                        });
                                    });
                                }
                                Err(message) => this.sheet_failed(message),
                            }
                        });
                    }
                });
                rows.push(div().flex().child(generate).into_any_element());
                rows.push(Textarea::new(body).h(px(150.)).into_any_element());
                let pre = self.button(
                    "prerelease",
                    Btn::new("Pre-release").on(*prerelease),
                    cx,
                    move |this, _, _| {
                        if let Some(Kind::Release { prerelease, .. }) = this.sheet_kind(serial) {
                            *prerelease = !*prerelease;
                        }
                    },
                );
                let newest = self.button(
                    "latest",
                    Btn::new("Set as latest")
                        .on(*latest && !*prerelease)
                        .enabled(!*prerelease),
                    cx,
                    move |this, _, _| {
                        if let Some(Kind::Release { latest, .. }) = this.sheet_kind(serial) {
                            *latest = !*latest;
                        }
                    },
                );
                rows.push(
                    div()
                        .flex()
                        .gap(px(8.))
                        .child(pre)
                        .child(newest)
                        .into_any_element(),
                );
                (format!("New release of {repo}"), "Save draft".into())
            }
            Kind::Dispatch {
                workflow,
                branch,
                inputs,
                fields,
                ..
            } => {
                rows.push(field("BRANCH", Input::new(branch)).into_any_element());
                if inputs.loading {
                    rows.push(busy().into_any_element());
                }
                if let Some(error) = &inputs.error {
                    rows.push(problem(error).into_any_element());
                }
                for (index, (input, state)) in
                    inputs.value.iter().flatten().zip(fields.iter()).enumerate()
                {
                    let mark = if input.required { " (required)" } else { "" };
                    let name = format!("{}{mark}", input.name);
                    let options: Vec<String> = match input.kind.as_str() {
                        "boolean" => vec!["true".into(), "false".into()],
                        _ => input.options.clone(),
                    };
                    let control = if options.is_empty() {
                        Input::new(state).into_any_element()
                    } else {
                        let current = state.read(cx).value().to_string();
                        let mut row = div().flex().flex_wrap().gap(px(6.));
                        for (choice, option) in options.into_iter().enumerate() {
                            let (state, picked) = (state.clone(), option.clone());
                            row = row.child(self.button(
                                ("option", index * 100 + choice),
                                Btn::new(option.clone()).on(option == current),
                                cx,
                                move |_, window, cx| super::set_text(&state, &picked, window, cx),
                            ));
                        }
                        row.into_any_element()
                    };
                    let mut block = field(&name, control);
                    if !input.description.is_empty() {
                        block = block.child(faint(input.description.clone()));
                    }
                    rows.push(block.into_any_element());
                }
                (format!("Run {}", workflow.name), "Run workflow".into())
            }
            Kind::Manage {
                list,
                chosen,
                search,
                choices,
                ..
            } => {
                rows.push(Input::new(search).into_any_element());
                if let Some(error) = &choices.error {
                    rows.push(problem(error).into_any_element());
                }
                if choices.loading {
                    rows.push(busy().into_any_element());
                }
                for (index, choice) in choices.value.iter().flatten().take(100).enumerate() {
                    let id = choice.id.clone();
                    let on = chosen.contains(&id);
                    rows.push(
                        self.pressable(("choice", index), cx, move |this, _, _| {
                            if let Some(Kind::Manage { chosen, .. }) = this.sheet_kind(serial) {
                                match chosen.iter().position(|c| *c == id) {
                                    Some(at) => drop(chosen.remove(at)),
                                    None => chosen.push(id.clone()),
                                }
                            }
                        })
                        .flex()
                        .items_center()
                        .gap(px(8.))
                        .px(px(8.))
                        .py(px(4.))
                        .rounded(px(7.))
                        .hover(|d| d.bg(rgba(t.raise_2)))
                        .child(
                            div()
                                .w(px(14.))
                                .when(on, |d| d.child(icon("check", 14., t.text))),
                        )
                        .when_some(choice.color.as_deref().and_then(hex), |d, color| {
                            d.child(dot(color))
                        })
                        .child(choice.title.clone())
                        .into_any_element(),
                    );
                }
                let name = match list {
                    ManagedList::Reviewers => "Request reviewers",
                    ManagedList::Assignees => "Assignees",
                    ManagedList::Labels => "Labels",
                };
                (name.into(), "Save".into())
            }
            Kind::Collaborator {
                repo,
                login,
                permission,
            } => {
                rows.push(muted(repo.clone()).into_any_element());
                rows.push(Input::new(login).into_any_element());
                let owner = repo.split_once('/').map_or("", |p| p.0);
                // A personal repository has one level of access; only organisations choose.
                if self.store.viewer.as_ref().is_some_and(|v| v.login == owner) {
                    rows.push(faint("They will be able to read and push.").into_any_element());
                } else {
                    let picker = self.segments(
                        "permission",
                        &[
                            ("pull", "Read"),
                            ("triage", "Triage"),
                            ("push", "Write"),
                            ("maintain", "Maintain"),
                            ("admin", "Admin"),
                        ],
                        *permission,
                        cx,
                        move |this, picked, _, _| {
                            if let Some(Kind::Collaborator { permission, .. }) =
                                this.sheet_kind(serial)
                            {
                                *permission = picked;
                            }
                        },
                    );
                    rows.push(div().flex().child(picker).into_any_element());
                }
                ("Add collaborator".into(), "Add".into())
            }
            Kind::Rename { title, .. } => {
                rows.push(Input::new(title).into_any_element());
                ("Edit title".into(), "Save".into())
            }
            Kind::Edit { target, body } => {
                rows.push(Textarea::new(body).h(px(260.)).into_any_element());
                let head = match target {
                    EditTarget::Body(_) => "Edit description",
                    EditTarget::Comment(..) => "Edit comment",
                };
                (head.into(), "Save".into())
            }
            Kind::Review {
                item,
                verdict,
                body,
            } => {
                let mine = self
                    .store
                    .viewer
                    .as_ref()
                    .is_some_and(|v| v.login == item.author);
                // GitHub does not let authors approve or reject their own work.
                let choices: Vec<(Verdict, &str)> = Verdict::ALL
                    .iter()
                    .filter(|v| !(mine || item.state != ItemState::Open) || **v == Verdict::Comment)
                    .map(|v| (*v, v.label()))
                    .collect();
                let picker = self.segments(
                    "verdict",
                    &choices,
                    *verdict,
                    cx,
                    move |this, picked, _, _| {
                        if let Some(Kind::Review { verdict, .. }) = this.sheet_kind(serial) {
                            *verdict = picked;
                        }
                    },
                );
                rows.push(
                    muted(format!("{} — {}", item.reference(), item.title)).into_any_element(),
                );
                rows.push(div().flex().child(picker).into_any_element());
                rows.push(Textarea::new(body).h(px(120.)).into_any_element());
                let drafts = self.drafts.get(&item.id);
                if let Some(draft) = drafts {
                    rows.push(
                        faint(match draft.comments.len() {
                            1 => "1 comment on a line goes with it".to_string(),
                            n => format!("{n} comments on lines go with it"),
                        })
                        .into_any_element(),
                    );
                    rows.extend(draft.comments.iter().map(|c| {
                        muted(format!(
                            "{} · {}: {}",
                            c.range.path,
                            c.range.label(),
                            c.body
                        ))
                        .truncate()
                        .into_any_element()
                    }));
                    if draft.commit.is_some() && draft.commit != item.head_sha {
                        rows.push(problem("New commits arrived since these comments were written. Some may no longer fit.").into_any_element());
                    }
                }
                danger = *verdict == Verdict::RequestChanges;
                ("Review pull request".into(), "Submit review".into())
            }
            Kind::Confirm {
                title,
                text,
                button,
                ..
            } => {
                rows.push(muted(text.clone()).into_any_element());
                (title.clone(), button.clone())
            }
        };
        let _ = RepoTab::Code;
        (head, rows, button, danger)
    }
}
