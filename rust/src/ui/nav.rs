//! Getting about: the sections along the top, and the list of repositories down the side.

use super::controls::*;
use super::theme::th;
use super::{Btn, OpenSettings};
use crate::app::state::{Area, RunFilter, Selection};
use crate::app::Main;
use crate::model::*;
use gpui_kit::component::input::Input;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;

/// The sections along the top, in the order of ⌘1 to ⌘5.
pub(super) const SECTIONS: [(Area, &str); 5] = [
    (Area::Repos, "Repositories"),
    (Area::Pulls, "Pull Requests"),
    (Area::Issues, "Issues"),
    (Area::Actions, "Actions"),
    (Area::Projects, "Projects"),
];

impl Main {
    pub(super) fn top_bar(&mut self, narrow: bool, cx: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        let area = self.location.selection.area();
        let counted = |name: &str, count: i64| {
            if count > 0 {
                format!("{name}  {count}")
            } else {
                name.to_string()
            }
        };
        let waiting = self
            .store
            .pulls
            .get(&PrFilter::ALL[0])
            .map_or(0, ItemPages::count);
        let names = SECTIONS.map(|(area, name)| match area {
            Area::Pulls => (area, counted(name, waiting)),
            Area::Issues => (area, counted(name, self.store.issues.count())),
            _ => (area, name.to_string()),
        });
        let names: Vec<(Area, &str)> = names.iter().map(|n| (n.0, n.1.as_str())).collect();
        let sections = self.segments("areas", &names, area, cx, |this, area, _, cx| {
            this.show_area(area, cx)
        });
        let back = self.button(
            "back",
            Btn::square("left", "Back (⌘[)").enabled(!self.back.is_empty()),
            cx,
            |this, _, cx| this.go_back(cx),
        );
        let forward = self.button(
            "forward",
            Btn::square("right", "Forward (⌘])").enabled(!self.forward.is_empty()),
            cx,
            |this, _, cx| this.go_forward(cx),
        );
        // In a narrow window the two wide buttons keep only their icons.
        let jump = if narrow {
            Btn::square("search", "Quick open (⌘K)")
        } else {
            Btn::new("Quick open  ⌘K").icon("search")
        };
        let jump = self.button("quick", jump, cx, |this, window, cx| {
            this.open_quick(window, cx)
        });
        let new = if narrow {
            Btn::square("plus", "New Pull Request")
        } else {
            Btn::new("New Pull Request").icon("plus")
        };
        let new = self.button("new-pr", new.primary(), cx, |this, window, cx| {
            this.open_new_pull_request(None, window, cx)
        });
        let refresh = self.button(
            "refresh",
            Btn::square("restart", "Refresh (⌘R)").busy(self.refreshing),
            cx,
            |this, _, cx| this.reload(cx),
        );
        let unread = self.store.unread();
        let inbox = if unread > 0 {
            Btn::new(unread.to_string())
                .icon("inbox")
                .tip("Notifications")
        } else {
            Btn::square("inbox", "Notifications")
        };
        let inbox = self.button("inbox", inbox.on(area == Area::Inbox), cx, |this, _, cx| {
            this.show_area(Area::Inbox, cx)
        });
        let settings = self.button(
            "settings",
            Btn::square("gear", "Settings (⌘,)"),
            cx,
            |_, window, cx| window.dispatch_action(Box::new(OpenSettings), cx),
        );
        let login = self
            .store
            .viewer
            .as_ref()
            .map_or(String::new(), |v| v.login.clone());
        let account = self.account_menu(login, cx);
        let offer = matches!(self.updater, crate::update::State::Available(_)).then(|| {
            self.button(
                "install",
                Btn::new("Update and Relaunch"),
                cx,
                |this, _, cx| this.install_update(cx),
            )
        });
        let updated = self
            .store
            .last_updated
            .filter(|_| !narrow)
            .map(|d| format!("Updated {}", ago(Some(d))))
            .unwrap_or_default();
        div()
            .flex()
            .flex_none()
            .items_center()
            .gap(px(8.))
            .h(px(48.))
            .pl(px(86.))
            .pr(px(12.))
            .border_b_1()
            .border_color(rgba(t.line))
            .child(back)
            .child(forward)
            .child(sections)
            .child(div().flex_1())
            .when(self.demo, |d| d.child(chip("Demo", Some(t.amber))))
            .child(faint(updated))
            .children(offer)
            .child(jump)
            .child(new)
            .child(refresh)
            .child(inbox)
            .child(settings)
            .child(account)
    }

    /// The kinds of pull request or run, under the bar, while one of those sections is shown.
    pub(super) fn filter_bar(&mut self, cx: &mut Context<Self>) -> Option<Div> {
        let row = match self.location.selection.clone() {
            Selection::Pulls(chosen) => {
                let names: Vec<(PrFilter, String)> = PrFilter::ALL
                    .into_iter()
                    .map(|filter| {
                        let count = self.store.pulls.get(&filter).map_or(0, ItemPages::count);
                        let name = filter.title();
                        let name = if count > 0 {
                            format!("{name}  {count}")
                        } else {
                            name.to_string()
                        };
                        (filter, name)
                    })
                    .collect();
                let names: Vec<(PrFilter, &str)> =
                    names.iter().map(|n| (n.0, n.1.as_str())).collect();
                self.segments("pull-kinds", &names, chosen, cx, |this, filter, _, cx| {
                    this.show(Selection::Pulls(filter), cx)
                })
            }
            Selection::Runs(chosen) => {
                let names: Vec<(RunFilter, &str)> =
                    RunFilter::ALL.iter().map(|f| (*f, f.title())).collect();
                self.segments("run-kinds", &names, chosen, cx, |this, filter, _, cx| {
                    this.show(Selection::Runs(filter), cx)
                })
            }
            _ => return None,
        };
        Some(div().flex().flex_none().px(px(12.)).pt(px(10.)).child(row))
    }

    fn side_row(
        &self,
        id: impl Into<ElementId>,
        image: &str,
        text: &str,
        count: String,
        selection: Selection,
        cx: &mut Context<Self>,
    ) -> Stateful<Div> {
        let t = th();
        let selected = self.location.selection == selection;
        self.pressable(id, cx, move |this, _, cx| this.show(selection.clone(), cx))
            .flex()
            .flex_none()
            .items_center()
            .gap(px(8.))
            .h(px(30.))
            .px(px(9.))
            .rounded(px(8.))
            .font_weight(FontWeight::MEDIUM)
            .text_color(rgb(if selected { t.text } else { t.text_2 }))
            .when(selected, |d| d.bg(rgba(t.raise_2)))
            .hover(|d| d.bg(rgba(t.raise_2)))
            .child(icon(
                image,
                14.,
                if selected { t.accent_text } else { t.text_3 },
            ))
            .child(div().flex_1().min_w_0().truncate().child(text.to_string()))
            .when(!count.is_empty(), |d| d.child(faint(count)))
    }

    /// A repository in the list, with the button that pins it to the top.
    fn repo_side_row(
        &self,
        id: (&'static str, usize),
        name: &str,
        pinned: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let (prs, issues) = self.store.open_counts(name).unwrap_or_default();
        let count = |image: &str, total: i64| {
            (total > 0).then(|| {
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(3.))
                    .child(icon(image, 12., t.text_3))
                    .child(faint(total.to_string()))
            })
        };
        let repo = name.to_string();
        let pin = div()
            .flex_none()
            .invisible()
            .group_hover("side-repo", |d| d.visible())
            .child(
                self.pressable((id.0, id.1 + 1000), cx, move |this, _, _| {
                    let pins = &mut this.settings.pinned;
                    match pins.iter().position(|p| p == &repo) {
                        Some(at) => {
                            pins.remove(at);
                        }
                        None => pins.push(repo.clone()),
                    }
                    this.save_settings();
                })
                .aria_label(if pinned { "Unpin" } else { "Pin" })
                .child(icon(if pinned { "close" } else { "plus" }, 12., t.text_3)),
            );
        // Pinned ones have no owner heading, but their names are what matter in a narrow column.
        let short = name.split_once('/').map_or(name, |p| p.1);
        // A red or amber dot says that a run of it failed or is under way.
        let trouble = self
            .store
            .runs
            .iter()
            .filter(|r| r.repo() == name)
            .map(Run::state)
            .find(|s| *s == RunState::Failure || s.active());
        self.side_row(
            id,
            "repo",
            short,
            String::new(),
            Selection::Repo(name.into()),
            cx,
        )
        .children(count("pr", prs))
        .children(count("issue", issues))
        .children(trouble.map(|state| dot(run_color(state))))
        .group("side-repo")
        .child(pin)
        .into_any_element()
    }

    /// A heading of the repository list that folds what is under it. Says whether that is to be shown.
    fn section(
        &self,
        rows: &mut Vec<AnyElement>,
        name: &str,
        starts_folded: bool,
        cx: &mut Context<Self>,
    ) -> bool {
        // `folded` records the headings that are not as they start.
        let folded = self.settings.folded.iter().any(|f| f == name) != starts_folded;
        let name = SharedString::from(name.to_string());
        let heading = name.clone();
        rows.push(
            self.pressable(name.clone(), cx, move |this, _, _| {
                let changed = &mut this.settings.folded;
                match changed.iter().position(|f| f.as_str() == name.as_ref()) {
                    Some(at) => {
                        changed.remove(at);
                    }
                    None => changed.push(name.to_string()),
                }
                this.save_settings();
            })
            .flex()
            .flex_none()
            .items_center()
            .child(label(heading).flex_1())
            .child(icon(
                if folded { "right" } else { "chevron" },
                10.,
                th().text_3,
            ))
            .into_any_element(),
        );
        !folded
    }

    /// Every repository, pinned ones first and the rest under their owners.
    pub(super) fn repo_list(&mut self, narrow: bool, cx: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        let mut rows: Vec<AnyElement> = Vec::new();
        rows.push(
            self.side_row(
                "overview",
                "home",
                "Overview",
                String::new(),
                Selection::Overview,
                cx,
            )
            .into_any_element(),
        );
        rows.push(
            self.side_row(
                "repositories",
                "list",
                "All Repositories",
                self.store.repos.len().to_string(),
                Selection::Repositories,
                cx,
            )
            .into_any_element(),
        );
        if self.section(&mut rows, "SAVED SEARCHES", false, cx) {
            for (index, (title, query)) in self.store.personal.searches.iter().enumerate() {
                let (title, query) = (title.clone(), query.clone());
                rows.push(
                    self.small(("saved", index), title.clone(), cx, move |this, _, cx| {
                        this.show_search(title.clone(), query.clone(), cx)
                    }),
                );
            }
            rows.push(
                self.small("save-query", "+ Save search", cx, |this, w, cx| {
                    this.new_search(w, cx)
                }),
            );
        }
        let filter = self.fields.filter_repos.read(cx).value().to_lowercase();
        let pinned = self.settings.pinned.clone();
        let shown: Vec<&String> = pinned
            .iter()
            .filter(|p| p.to_lowercase().contains(&filter))
            .collect();
        if !shown.is_empty() && self.section(&mut rows, "PINNED", false, cx) {
            for (index, name) in shown.into_iter().enumerate() {
                rows.push(self.repo_side_row(("pinned", index), name, true, cx));
            }
        }
        // One's own first, then the other owners by name.
        let me = self
            .store
            .viewer
            .as_ref()
            .map_or(String::new(), |v| v.login.clone());
        let mut owners: Vec<(String, Vec<String>)> = Vec::new();
        for repo in &self.store.repos {
            let name = &repo.full_name;
            if pinned.contains(name) || !name.to_lowercase().contains(&filter) {
                continue;
            }
            let owner = name.split_once('/').map_or("", |p| p.0);
            match owners.iter_mut().find(|o| o.0 == owner) {
                Some(found) => found.1.push(name.clone()),
                None => owners.push((owner.to_string(), vec![name.clone()])),
            }
        }
        owners.sort_by_key(|o| (o.0 != me, o.0.to_lowercase()));
        if owners.is_empty() && !filter.is_empty() {
            rows.push(
                faint("No matching repository")
                    .px(px(12.))
                    .into_any_element(),
            );
        }
        let mut index = 0;
        for (owner, mut names) in owners {
            if !self.section(&mut rows, &owner.to_uppercase(), false, cx) {
                continue;
            }
            names.sort_by_key(|n| n.to_lowercase());
            for name in names {
                rows.push(self.repo_side_row(("repo", index), &name, false, cx));
                index += 1;
            }
        }
        div()
            .flex()
            .flex_col()
            .flex_none()
            .w(px(if narrow { 220. } else { 270. }))
            .border_r_1()
            .border_color(rgba(t.line))
            .child(
                div()
                    .flex_none()
                    .p(px(10.))
                    .pb(px(6.))
                    .child(Input::new(&self.fields.filter_repos)),
            )
            .child(
                div()
                    .id("repo-list")
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .gap(px(2.))
                    .px(px(10.))
                    .pb(px(10.))
                    .overflow_y_scroll()
                    .children(rows),
            )
    }

    fn account_menu(&self, login: String, cx: &mut Context<Self>) -> Div {
        let rows = vec![
            self.menu_row(
                "account-settings",
                false,
                "Settings…",
                cx,
                |this, _, _| this.settings_open = true,
            ),
            self.menu_row("account-refresh", false, "Refresh", cx, |this, _, cx| {
                this.reload(cx)
            }),
            self.menu_row(
                "account-profile",
                false,
                "Your GitHub Profile",
                cx,
                move |_, _, cx| {
                    cx.open_url(&format!("https://{}/{login}", crate::github::web_host()))
                },
            ),
            self.menu_row("account-out", false, "Sign Out", cx, |this, _, _| {
                let text = if this.demo {
                    "Leave the demo?"
                } else {
                    "PRimeRust forgets this account on this Mac."
                };
                this.confirm("Sign out", text, "Sign Out", |this, _| {
                    this.sign_out(None);
                    this.starting = false;
                });
            }),
        ];
        self.drop_down("account", Btn::square("user", "Account"), rows, cx)
    }
}
