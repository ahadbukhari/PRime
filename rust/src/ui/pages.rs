//! The pages without a list column: Overview, Repositories, Projects and a project's board.

use super::controls::*;
use super::theme::th;
use crate::app::state::{RepoTab, Route, RunFilter, Selection};
use crate::app::Main;
use crate::model::*;
use gpui_kit::component::input::Input;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;

/// A project card being dragged to another column.
#[derive(Clone)]
struct DraggedCard {
    id: String,
    title: String,
}

impl Render for DraggedCard {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        div()
            .w(px(240.))
            .p(px(9.))
            .rounded(px(9.))
            .bg(rgb(t.card))
            .border_1()
            .border_color(rgb(t.accent))
            .text_color(rgb(t.text))
            .font_family("Inter")
            .text_size(px(12.))
            .shadow_lg()
            .child(self.title.clone())
    }
}

/// A page that fills the space beside the sidebar and scrolls.
fn page(id: &'static str) -> Stateful<Div> {
    div()
        .id(id)
        .flex()
        .flex_col()
        .flex_1()
        .min_w_0()
        .min_h_0()
        .gap(px(12.))
        .overflow_y_scroll()
}

impl Main {
    #[allow(clippy::too_many_arguments)]
    fn stat(
        &self,
        id: &'static str,
        image: &str,
        name: &str,
        value: i64,
        color: u32,
        selection: Selection,
        cx: &mut Context<Self>,
    ) -> Stateful<Div> {
        let t = th();
        self.pressable(id, cx, move |this, _, cx| this.show(selection.clone(), cx))
            .flex()
            .flex_col()
            .flex_1()
            .min_w(px(150.))
            .gap(px(4.))
            .p(px(14.))
            .rounded(px(14.))
            .bg(rgb(t.card))
            .border_1()
            .border_color(rgba(t.line))
            .hover(|d| d.border_color(rgba(t.line_2)))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(7.))
                    .child(icon(image, 14., color))
                    .child(muted(name.to_string())),
            )
            .child(
                div()
                    .font_family("Inter Display")
                    .text_size(px(28.))
                    .child(value.to_string()),
            )
    }

    pub(super) fn overview_page(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let count = |filter| self.store.pulls.get(&filter).map_or(0, ItemPages::count);
        let (reviews, created) = (count(PrFilter::ReviewRequested), count(PrFilter::Created));
        let failed = self
            .store
            .runs
            .iter()
            .filter(|r| r.state() == RunState::Failure)
            .count() as i64;
        let stats = [
            self.stat(
                "s-review",
                "eye",
                "Review requests",
                reviews,
                t.amber,
                Selection::Pulls(PrFilter::ReviewRequested),
                cx,
            ),
            self.stat(
                "s-mine",
                "pr",
                "Your pull requests",
                created,
                t.green,
                Selection::Pulls(PrFilter::Created),
                cx,
            ),
            self.stat(
                "s-issues",
                "issue",
                "Assigned issues",
                self.store.issues.count(),
                t.blue,
                Selection::Issues,
                cx,
            ),
            self.stat(
                "s-failed",
                "warning",
                "Failed runs",
                failed,
                t.red,
                Selection::Runs(RunFilter::Failed),
                cx,
            ),
            self.stat(
                "s-unread",
                "inbox",
                "Unread",
                self.store.unread() as i64,
                t.purple,
                Selection::Inbox,
                cx,
            ),
        ];
        let mut body = page("overview").child(
            div()
                .flex()
                .flex_none()
                .flex_wrap()
                .gap(px(12.))
                .children(stats),
        );
        let sections = [
            (
                "Waiting for your review",
                PrFilter::ReviewRequested,
                "o-review",
            ),
            ("Your open pull requests", PrFilter::Created, "o-mine"),
        ];
        for (heading, filter, id) in sections {
            let items: Vec<WorkItem> = self
                .store
                .pulls
                .get(&filter)
                .map(|p| p.items.iter().take(6).cloned().collect())
                .unwrap_or_default();
            let mut section = card()
                .flex_none()
                .pb(px(6.))
                .child(label(heading.to_uppercase()));
            if items.is_empty() {
                section = section.child(muted("Nothing here.").px(px(12.)).py(px(8.)));
            }
            for (index, item) in items.into_iter().enumerate() {
                section = section.child(self.item_row((id, index), item, cx, true));
            }
            body = body.child(section);
        }
        let runs: Vec<Run> = self
            .store
            .runs
            .iter()
            .filter(|r| r.state() == RunState::Failure || r.state().active())
            .take(6)
            .cloned()
            .collect();
        if !runs.is_empty() {
            let mut section = card()
                .flex_none()
                .pb(px(6.))
                .child(label("FAILING AND RUNNING"));
            for (index, run) in runs.into_iter().enumerate() {
                section = section.child(self.run_row(("o-run", index), run, cx, true));
            }
            body = body.child(section);
        }
        body.into_any_element()
    }

    pub(super) fn repositories_page(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let search = self.search_text(cx).to_lowercase();
        let repos: Vec<Repo> = self
            .store
            .repos
            .iter()
            .filter(|r| {
                r.full_name.to_lowercase().contains(&search)
                    || r.description.to_lowercase().contains(&search)
            })
            .take(200)
            .cloned()
            .collect();
        let empty_text = if self.refreshing {
            "Loading…"
        } else {
            "No repositories."
        };
        let mut list = div()
            .id("repo-list")
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .py(px(6.))
            .overflow_y_scroll();
        if repos.is_empty() {
            list = list.child(muted(empty_text).px(px(14.)).py(px(10.)));
        }
        for (index, repo) in repos.into_iter().enumerate() {
            let name = repo.full_name.clone();
            let language = repo.language.clone().map(|language| {
                let color = repo
                    .language_color
                    .as_deref()
                    .and_then(hex)
                    .unwrap_or(t.text_3);
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(5.))
                    .child(dot(color))
                    .child(faint(language))
            });
            let under = if repo.description.is_empty() {
                format!("Pushed {}", ago(repo.pushed_at))
            } else {
                repo.description.clone()
            };
            let count = |image: &str, n: i64| {
                (n > 0).then(|| {
                    div()
                        .flex()
                        .flex_none()
                        .items_center()
                        .gap(px(3.))
                        .child(icon(image, 12., t.text_3))
                        .child(faint(n.to_string()))
                })
            };
            list = list.child(
                list_row(
                    ("repository", index),
                    icon("repo", 15., t.text_3),
                    &repo.full_name,
                    under,
                    false,
                )
                .when(repo.private, |d| d.child(chip("Private", None)))
                .when(repo.fork, |d| d.child(chip("Fork", None)))
                .when(repo.archived, |d| d.child(chip("Archived", Some(t.amber))))
                .children(language)
                .when(repo.stars > 0, |d| {
                    d.child(faint(format!("★ {}", repo.stars)))
                })
                .children(count("pr", repo.open_prs))
                .children(count("issue", repo.open_issues))
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.open_repo(&name, RepoTab::Code, cx);
                })),
            );
        }
        card()
            .flex_1()
            .min_w_0()
            .child(
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(10.))
                    .p(px(12.))
                    .border_b_1()
                    .border_color(rgba(t.line))
                    .child(div().flex_1().child(title("Repositories")))
                    .child(div().w(px(280.)).child(Input::new(&self.fields.search))),
            )
            .child(list)
            .into_any_element()
    }

    pub(super) fn projects_page(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let mut body = page("projects").child(title("Projects"));
        if let Some(error) = &self.store.projects_error {
            body = body.child(problem(error));
        }
        if self.store.projects.is_empty() {
            let text = if self.refreshing {
                "Loading…"
            } else {
                "No projects."
            };
            return body.child(muted(text)).into_any_element();
        }
        let mut grid = div().flex().flex_none().flex_wrap().gap(px(12.));
        for (index, project) in self.store.projects.clone().into_iter().enumerate() {
            let id = project.id.clone();
            grid = grid.child(
                self.pressable(("project-card", index), cx, move |this, _, cx| {
                    this.show(Selection::Project(id.clone()), cx)
                })
                .flex()
                .flex_col()
                .w(px(300.))
                .gap(px(6.))
                .p(px(14.))
                .rounded(px(14.))
                .bg(rgb(t.card))
                .border_1()
                .border_color(rgba(t.line))
                .hover(|d| d.border_color(rgba(t.line_2)))
                .child(
                    div()
                        .flex()
                        .items_center()
                        .gap(px(7.))
                        .child(icon("board", 14., t.text_3))
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .truncate()
                                .font_weight(FontWeight::SEMIBOLD)
                                .child(project.title.clone()),
                        )
                        .when(project.closed, |d| d.child(chip("Closed", Some(t.red)))),
                )
                .child(
                    muted(if project.summary.is_empty() {
                        "No description.".into()
                    } else {
                        project.summary.clone()
                    })
                    .truncate(),
                )
                .child(faint(format!(
                    "{} #{} · {} items · {}",
                    project.owner,
                    project.number,
                    project.item_count,
                    ago(project.updated_at)
                ))),
            );
        }
        body.child(grid).into_any_element()
    }

    pub(super) fn project_page(
        &mut self,
        id: &str,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let project = self
            .store
            .projects
            .iter()
            .find(|p| p.id == id)
            .cloned()
            .unwrap_or_default();
        let overview = self.project_overview;
        let tabs = self.segments(
            "project-tab",
            &[(false, "Board"), (true, "Overview")],
            overview,
            cx,
            |this, overview, _, _| {
                this.project_overview = overview;
            },
        );
        let url = project.url.clone();
        let open = self.button(
            "project-open",
            Btn::square("open", "Open on GitHub").enabled(!url.is_empty()),
            cx,
            move |_, _, cx| cx.open_url(&url),
        );
        let name = if project.title.is_empty() {
            "Project"
        } else {
            &project.title
        };
        let header = div()
            .flex()
            .flex_none()
            .items_center()
            .gap(px(10.))
            .child(div().flex_1().min_w_0().child(title(name)))
            .child(tabs)
            .when(!overview, |d| {
                d.child(div().w(px(240.)).child(Input::new(&self.fields.search)))
            })
            .child(open);
        let body = if overview {
            self.project_overview_body(id, cx)
        } else {
            self.board_body(id, cx)
        };
        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .min_h_0()
            .gap(px(10.))
            .child(header)
            .child(body)
            .into_any_element()
    }

    fn board_body(&mut self, id: &str, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let load = self.store.boards.get(id);
        let error = load.and_then(|l| l.error.clone());
        let Some(board) = load.and_then(|l| l.value.clone()) else {
            return match error {
                Some(error) => problem(&error).into_any_element(),
                None => busy().into_any_element(),
            };
        };
        let search = self.search_text(cx);
        let movable = board.status_field.is_some();
        let mut columns: Vec<(Option<String>, String, String)> = board
            .columns
            .iter()
            .map(|c| (Some(c.id.clone()), c.name.clone(), c.color.clone()))
            .collect();
        if board.cards.iter().any(|c| c.status.is_none()) || columns.is_empty() {
            columns.insert(0, (None, "No Status".into(), "GRAY".into()));
        }
        let mut row = div()
            .id("board")
            .flex()
            .flex_1()
            .min_h_0()
            .gap(px(10.))
            .overflow_x_scroll();
        let mut card_index = 0;
        for (column, (option, name, color)) in columns.into_iter().enumerate() {
            let cards: Vec<ProjectCard> = board
                .cards
                .iter()
                .filter(|c| c.status == option && c.item.matches(&search))
                .cloned()
                .collect();
            let mut stack = div()
                .id(("column", column))
                .flex()
                .flex_col()
                .flex_1()
                .min_h_0()
                .gap(px(6.))
                .p(px(8.))
                .overflow_y_scroll();
            let count = cards.len();
            for item in cards {
                stack = stack.child(self.board_card(card_index, item, movable, cx));
                card_index += 1;
            }
            let project = id.to_string();
            let target = option.clone();
            row = row.child(
                card()
                    .flex_none()
                    .w(px(270.))
                    .drag_over::<DraggedCard>(move |style, _, _, _| {
                        style.border_color(rgb(t.accent))
                    })
                    .on_drop(cx.listener(move |this, dragged: &DraggedCard, _, cx| {
                        this.move_card(&project, &dragged.id, target.clone(), cx);
                    }))
                    .child(
                        div()
                            .flex()
                            .flex_none()
                            .items_center()
                            .gap(px(8.))
                            .px(px(10.))
                            .pt(px(9.))
                            .child(label_chip(&name, &color))
                            .child(faint(count.to_string())),
                    )
                    .child(stack),
            );
        }
        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .gap(px(8.))
            .children(error.map(|e| problem(&e)))
            .child(row)
            .into_any_element()
    }

    fn board_card(
        &mut self,
        index: usize,
        card: ProjectCard,
        movable: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let item = card.item;
        let dragged = DraggedCard {
            id: card.id,
            title: item.title.clone(),
        };
        let route = Route::Item(Box::new(item.clone()));
        let under = if item.number == 0 {
            "Draft".to_string()
        } else {
            item.reference()
        };
        self.pressable(("board-card", index), cx, move |this, _, cx| {
            this.open(route.clone(), cx)
        })
        .flex()
        .flex_col()
        .flex_none()
        .gap(px(5.))
        .p(px(9.))
        .rounded(px(9.))
        .border_1()
        .border_color(rgba(t.line))
        .bg(rgba(t.raise))
        .hover(|d| d.bg(rgba(t.raise_2)))
        .when(movable, |d| {
            d.on_drag(dragged, |dragged, _, _, cx| cx.new(|_| dragged.clone()))
        })
        .child(
            div()
                .flex()
                .items_start()
                .gap(px(6.))
                .child(item_icon(&item))
                .child(div().flex_1().min_w_0().child(item.title.clone())),
        )
        .child(
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .gap(px(5.))
                .child(faint(under))
                .children(
                    item.labels
                        .iter()
                        .take(3)
                        .map(|l| label_chip(&l.name, &l.color)),
                ),
        )
        .into_any_element()
    }

    fn project_overview_body(&mut self, id: &str, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let mut body = page("project-overview");
        let board = self.store.boards.get(id).and_then(|l| l.value.clone());
        if let Some(board) = &board {
            let total = board.cards.len();
            let done = board
                .cards
                .iter()
                .filter(|c| c.item.state != ItemState::Open)
                .count();
            let share = if total == 0 {
                0.
            } else {
                done as f32 / total as f32
            };
            let mut progress = panel()
                .child(
                    div()
                        .font_weight(FontWeight::SEMIBOLD)
                        .child(format!("Progress: {done} of {total} closed or merged")),
                )
                .child(
                    div()
                        .h(px(8.))
                        .w_full()
                        .rounded_full()
                        .bg(rgba(t.raise_3))
                        .child(
                            div()
                                .h_full()
                                .w(relative(share))
                                .rounded_full()
                                .bg(rgb(t.green)),
                        ),
                );
            let mut counts = div().flex().flex_wrap().gap(px(8.));
            for column in &board.columns {
                let n = board
                    .cards
                    .iter()
                    .filter(|c| c.status.as_deref() == Some(&column.id))
                    .count();
                counts = counts.child(label_chip(&format!("{} {n}", column.name), &column.color));
            }
            progress = progress.child(counts);
            body = body.child(progress);

            let mut people: Vec<(String, usize)> = Vec::new();
            for card in board.cards.iter().filter(|c| !c.item.author.is_empty()) {
                match people.iter_mut().find(|p| p.0 == card.item.author) {
                    Some(person) => person.1 += 1,
                    None => people.push((card.item.author.clone(), 1)),
                }
            }
            people.sort_by_key(|p| std::cmp::Reverse(p.1));
            if !people.is_empty() {
                let mut row = div().flex().flex_wrap().gap(px(14.));
                for (login, n) in people.into_iter().take(20) {
                    let picture = self.avatar(&login, 22., cx);
                    row = row.child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(6.))
                            .child(picture)
                            .child(login)
                            .child(faint(n.to_string())),
                    );
                }
                body = body.child(
                    panel()
                        .child(
                            div()
                                .font_weight(FontWeight::SEMIBOLD)
                                .child("Contributors"),
                        )
                        .child(row),
                );
            }
        }
        let load = self.store.project_info.get(id);
        match load.and_then(|l| l.value.clone()) {
            Some(info) => {
                let mut facts =
                    panel().child(div().font_weight(FontWeight::SEMIBOLD).child("About"));
                if let Some(public) = info.public {
                    facts = facts.child(muted(if public {
                        "Public project"
                    } else {
                        "Private project"
                    }));
                }
                if let Some(creator) = &info.creator {
                    facts = facts.child(muted(format!(
                        "Created by {creator} {}",
                        ago(info.created_at)
                    )));
                }
                for (index, repo) in info.repositories.into_iter().enumerate() {
                    let name = repo.clone();
                    facts = facts.child(
                        self.pressable(("project-repo", index), cx, move |this, _, cx| {
                            this.open_repo(&name, RepoTab::Code, cx)
                        })
                        .text_color(rgb(t.accent_text))
                        .child(repo),
                    );
                }
                body = body.child(facts);
                let readme = if info.readme.is_empty() {
                    muted("This project has no README.").into_any_element()
                } else {
                    super::conversation::markdown("project-readme", &info.readme).into_any_element()
                };
                body = body.child(
                    panel()
                        .child(div().font_weight(FontWeight::SEMIBOLD).child("README"))
                        .child(readme),
                );
            }
            None => {
                body = body.child(match load.and_then(|l| l.error.clone()) {
                    Some(error) => problem(&error),
                    None => busy(),
                });
            }
        }
        body.into_any_element()
    }
}
