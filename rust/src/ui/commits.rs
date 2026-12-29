//! Commit history: a repository's, a pull request's, and what one commit changed.

use super::controls::*;
use super::conversation::markdown;
use super::diffview::{code_text, number, prepare, wash};
use super::theme::th;
use crate::app::state::Route;
use crate::app::Main;
use crate::diff::{self, LineKind};
use crate::model::*;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;

/// Diff lines drawn on a commit page; the rest is on GitHub.
const COMMIT_LINES: usize = 2000;

pub(super) fn short(sha: &str) -> String {
    sha.chars().take(7).collect()
}

impl Main {
    fn commit_row(
        &mut self,
        index: usize,
        repo: &str,
        commit: &Commit,
        lanes: String,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let (repo, sha) = (repo.to_string(), commit.sha.clone());
        self.pressable(("history", index), cx, move |this, _, cx| {
            this.open(Route::Commit(repo.clone(), sha.clone()), cx)
        })
        .flex()
        .flex_none()
        .items_center()
        .gap(px(8.))
        .px(px(10.))
        .py(px(6.))
        .rounded(px(6.))
        .hover(|d| d.bg(rgba(t.raise_2)))
        .child(
            div()
                .font_family("Menlo")
                .text_color(rgb(t.text_2))
                .child(lanes.replace(' ', "\u{a0}")),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .truncate()
                .child(commit.headline.clone()),
        )
        .child(faint(format!("{} · {}", commit.author, ago(commit.date))))
        .child(
            div()
                .font_family("Menlo")
                .text_size(px(11.))
                .text_color(rgb(t.text_2))
                .child(short(&commit.sha)),
        )
        .into_any_element()
    }

    /// The rows of the commit list under `key`, or how reading it is going.
    fn commit_rows(&mut self, key: &str, repo: &str, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let load = self.store.commits.get(key);
        let error = load.and_then(|l| l.error.clone());
        let found = load.and_then(|l| l.value.clone());
        let mut rows = Vec::new();
        if let Some(error) = &error {
            rows.push(problem(error).into_any_element());
        }
        match found {
            Some(mut commits) => {
                if key.starts_with("pr:") {
                    commits.reverse();
                }
                for (index, (commit, lanes)) in commits.iter().zip(graph(&commits)).enumerate() {
                    rows.push(self.commit_row(index, repo, commit, lanes, cx));
                }
                if commits.is_empty() {
                    rows.push(muted("No commits.").p(px(10.)).into_any_element());
                }
            }
            None if error.is_none() => rows.push(busy().into_any_element()),
            None => {}
        }
        rows
    }

    /// A repository's Commits tab: the picked branch's history.
    pub(super) fn history_tab(&mut self, name: &str, cx: &mut Context<Self>) -> AnyElement {
        let branch = self.history_branch(name);
        let mut location = CodeLocation::root(self.store.repo_or_stub(name));
        location.branch = branch.clone();
        let picker = self.branch_picker(&location, cx);
        let key = format!("repo:{name}:{branch}");
        let mut rows = self.commit_rows(&key, name, cx);
        let load = self.store.commits.get(&key);
        let pages = self.store.commit_pages.get(&key).copied().unwrap_or(1);
        let more = load
            .and_then(|l| l.value.as_ref())
            .is_some_and(|c| c.len() >= pages * HISTORY_PAGE);
        if more {
            let loading = load.is_some_and(|l| l.loading);
            let repo = name.to_string();
            rows.push(
                self.button(
                    "older-commits",
                    Btn::new("Load older commits").busy(loading),
                    cx,
                    move |this, _, cx| {
                        let key = format!("repo:{repo}:{branch}");
                        *this.store.commit_pages.entry(key).or_insert(1) += 1;
                        this.load_history_of(&repo, &branch, true, cx);
                    },
                )
                .into_any_element(),
            );
        }
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(8.))
            .child(div().flex().gap(px(8.)).child(picker).child({
                let repo = name.to_string();
                self.small("analytics", "Insights", cx, move |this, _, cx| {
                    this.insights(repo.clone(), cx)
                })
            }))
            .child(card().flex_none().p(px(4.)).children(rows))
            .into_any_element()
    }

    pub(super) fn pull_commits_tab(
        &mut self,
        detail: &ItemDetail,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let key = format!("pr:{}", detail.item.id);
        let rows = self.commit_rows(&key, &detail.item.repo, cx);
        div()
            .id("pull-commits")
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .p(px(14.))
            .overflow_y_scroll()
            .children(rows)
            .into_any_element()
    }

    pub(super) fn commit_page(
        &mut self,
        repo: &str,
        sha: &str,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let load = self.store.commit.get(&format!("{repo}:{sha}"));
        let error = load.and_then(|l| l.error.clone());
        let found = load.and_then(|l| l.value.clone());
        let mut page = div()
            .id("commit-page")
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .gap(px(10.))
            .p(px(14.))
            .overflow_y_scroll();
        if let Some(error) = &error {
            page = page.child(problem(error));
        }
        let Some(detail) = found else {
            return match error {
                Some(_) => page,
                None => page.child(busy()),
            }
            .into_any_element();
        };
        let url = format!(
            "https://{}/{repo}/commit/{}",
            crate::github::web_host(),
            detail.commit.sha
        );
        let web = url.clone();
        let open = self.button(
            "commit-web",
            Btn::square("open", "Open on GitHub"),
            cx,
            move |_, _, cx| cx.open_url(&web),
        );
        let full = detail.commit.sha.clone();
        let copy = self.button(
            "commit-copy",
            Btn::square("copy", "Copy commit ID"),
            cx,
            move |this, _, cx| {
                cx.write_to_clipboard(ClipboardItem::new_string(full.clone()));
                this.toast("Commit ID copied.", cx);
            },
        );
        let rest = detail
            .message
            .split_once('\n')
            .map(|m| m.1.trim().to_string())
            .filter(|m| !m.is_empty());
        page = page
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(icon("commit", 16., t.text_3))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .child(title(&detail.commit.headline)),
                    )
                    .child(copy)
                    .child(open),
            )
            .child(faint(format!(
                "{repo} · {} · {} · {} · {} files · +{} −{}",
                short(&detail.commit.sha),
                detail.commit.author,
                ago(detail.commit.date),
                detail.files.len(),
                detail.additions,
                detail.deletions
            )));
        if let Some(rest) = rest {
            page = page.child(markdown("commit-message", &rest));
        }
        page.children(file_diffs(&detail.files)).into_any_element()
    }
}

/// The changes to each file, one card apiece, up to a length that stays quick to draw.
pub(super) fn file_diffs(files: &[ChangedFile]) -> Vec<Div> {
    let t = th();
    let mut blocks = Vec::new();
    let mut drawn = 0;
    for file in files {
        let mut block = card().flex_none().overflow_hidden().child(
            div()
                .flex()
                .gap(px(8.))
                .px(px(10.))
                .py(px(5.))
                .bg(rgba(t.raise_2))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .truncate()
                        .font_weight(FontWeight::SEMIBOLD)
                        .child(file.filename.clone()),
                )
                .child(
                    div()
                        .text_color(rgb(t.green))
                        .child(format!("+{}", file.additions)),
                )
                .child(
                    div()
                        .text_color(rgb(t.red))
                        .child(format!("−{}", file.deletions)),
                ),
        );
        let skipped = match (&file.patch, diff::deferral(file)) {
            (None, _) => Some("No diff to show."),
            (_, Some(reason)) => Some(reason),
            _ if drawn >= COMMIT_LINES => Some("The rest of this commit is on GitHub."),
            _ => None,
        };
        if let Some(reason) = skipped {
            blocks.push(block.child(muted(reason).p(px(10.))));
            continue;
        }
        let prepared = prepare(
            file.patch.as_deref().unwrap_or_default(),
            &file.filename,
            false,
        );
        let room = COMMIT_LINES - drawn;
        for (index, line) in prepared.lines.iter().take(room).enumerate() {
            let code = line.code();
            let mark = if line.kind == LineKind::Deletion {
                t.red
            } else {
                t.green
            };
            let colors = prepared.colors.get(&index).cloned().unwrap_or_default();
            let marks = prepared.emphasis.get(&index).cloned().unwrap_or_default();
            block = block.child(
                div()
                    .flex()
                    .font_family("Menlo")
                    .text_size(px(11.5))
                    .line_height(px(17.))
                    .map(|d| match wash(line.kind) {
                        Some(color) => d.bg(rgba(color)),
                        None => d,
                    })
                    .child(number(line.old))
                    .child(number(line.new))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .child(code_text(code, &colors, &marks, mark)),
                    ),
            );
        }
        if prepared.lines.len() > room {
            block = block.child(muted("The rest of this file is on GitHub.").p(px(10.)));
        }
        drawn += prepared.lines.len();
        blocks.push(block);
    }
    blocks
}

// One lane per outstanding parent. Rejoin an existing lane at a shared ancestor.
fn graph(commits: &[Commit]) -> Vec<String> {
    let mut lanes: Vec<&str> = Vec::new();
    commits
        .iter()
        .map(|c| {
            let at = lanes.iter().position(|s| *s == c.sha).unwrap_or_else(|| {
                lanes.push(&c.sha);
                lanes.len() - 1
            });
            let mut line: String = (0..lanes.len())
                .map(|i| if i == at { "● " } else { "│ " })
                .collect();
            lanes.remove(at);
            let mut insert = at;
            for p in &c.parents {
                if let Some(i) = lanes.iter().position(|s| *s == p) {
                    line.push_str(if i < at { "╯ " } else { "╰ " });
                } else {
                    if insert > at {
                        line.push_str("╲ ")
                    }
                    lanes.insert(insert, p);
                    insert += 1;
                }
            }
            line
        })
        .collect()
}
#[cfg(test)]
mod tests {
    use super::graph;
    use crate::model::Commit;
    #[test]
    fn fork_and_join() {
        let make = |sha: &str, p: Vec<&str>| Commit {
            sha: sha.into(),
            parents: p.into_iter().map(String::from).collect(),
            ..Default::default()
        };
        let g = graph(&[
            make("m", vec!["a", "b"]),
            make("a", vec!["p"]),
            make("b", vec!["p"]),
            make("p", vec![]),
        ]);
        assert_eq!(g, ["● ╲ ", "● │ ", "│ ● ╯ ", "● "]);
    }
}
