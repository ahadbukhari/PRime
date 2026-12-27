//! The panel under the menu bar item: the pull requests waiting, without opening the window.

use super::controls::*;
use super::theme::th;
use super::{OpenSettings, Refresh};
use crate::app::state::{Route, Selection};
use crate::app::Main;
use crate::model::*;
use crate::rate::{self, Resource};
use chrono::Utc;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::time::{Duration, Instant};

const WIDTH: f32 = 400.;
const LISTS: [(PrFilter, &str, &str, &str); 3] = [
    (
        PrFilter::ReviewRequested,
        "Needs review",
        "Nothing to review",
        "Review requests will show up here.",
    ),
    (
        PrFilter::Created,
        "Mine",
        "No open pull requests",
        "Pull requests you open will show up here.",
    ),
    (
        PrFilter::Assigned,
        "Assigned",
        "Nothing assigned to you",
        "Pull requests assigned to you will show up here.",
    ),
];

fn items(main: &Main, filter: PrFilter) -> &[WorkItem] {
    main.store
        .pulls
        .get(&filter)
        .map(|p| p.items.as_slice())
        .unwrap_or_default()
}

/// How many the list holds on GitHub, where that is more than has been read.
fn count(main: &Main, filter: PrFilter) -> usize {
    let total = main.store.pulls.get(&filter).map_or(0, |p| p.total) as usize;
    total.max(items(main, filter).len())
}

/// Every pull request with failing checks across the three lists, each once.
fn failing(main: &Main) -> Vec<WorkItem> {
    let mut seen = std::collections::HashSet::new();
    LISTS
        .iter()
        .flat_map(|l| items(main, l.0))
        .filter(|i| i.ci == CiStatus::Failure && seen.insert(i.id.clone()))
        .cloned()
        .collect()
}

/// The numbers beside the menu bar icon: reviews waiting, and checks failing.
pub fn status_title(main: &Main) -> String {
    if !main.signed_in {
        return String::new();
    }
    let reviews = count(main, PrFilter::ReviewRequested);
    let failed = failing(main).len();
    let mut parts = Vec::new();
    if reviews > 0 {
        parts.push(reviews.to_string());
    }
    if failed > 0 {
        parts.push(format!("✕ {failed}"));
    }
    parts.join("  ")
}

/// What the panel lists, copied out of the window's state.
struct Shown {
    lists: [Vec<WorkItem>; 3],
    totals: [usize; 3],
    failing: Vec<WorkItem>,
}

impl Shown {
    fn of(main: &Main) -> Self {
        Self {
            lists: LISTS.map(|l| items(main, l.0).to_vec()),
            totals: LISTS.map(|l| count(main, l.0)),
            failing: failing(main),
        }
    }
}

/// The same pull requests in the order they are shown, repository by repository.
fn grouped(list: &[WorkItem]) -> Vec<(String, Vec<WorkItem>)> {
    let mut groups: Vec<(String, Vec<WorkItem>)> = Vec::new();
    for item in list {
        match groups.iter_mut().find(|g| g.0 == item.repo) {
            Some(group) => group.1.push(item.clone()),
            None => groups.push((item.repo.clone(), vec![item.clone()])),
        }
    }
    groups
}

pub struct Panel {
    main: Entity<Main>,
    window: AnyWindowHandle,
    section: usize,
    failing_only: bool,
    highlighted: Option<String>,
    copied: Option<String>,
    scroll: ScrollHandle,
    focus: FocusHandle,
    opened: Instant,
}

impl Panel {
    pub fn new(
        main: Entity<Main>,
        main_window: AnyWindowHandle,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let focus = cx.focus_handle();
        focus.focus(window, cx);
        cx.observe(&main, |_, _, cx| cx.notify()).detach();
        cx.observe_window_activation(window, |this, window, _| {
            // A window is inactive for a moment while it is being made.
            if !window.is_window_active() && this.opened.elapsed() > Duration::from_millis(300) {
                window.remove_window();
            }
        })
        .detach();
        Self {
            main,
            window: main_window,
            section: 0,
            failing_only: false,
            highlighted: None,
            copied: None,
            scroll: ScrollHandle::new(),
            focus,
            opened: Instant::now(),
        }
    }

    fn shows_failing(&self, shown: &Shown) -> bool {
        self.failing_only && !shown.failing.is_empty()
    }

    fn groups(&self, shown: &Shown) -> Vec<(String, Vec<WorkItem>)> {
        if self.shows_failing(shown) {
            grouped(&shown.failing)
        } else {
            grouped(&shown.lists[self.section])
        }
    }

    fn rows(&self, cx: &App) -> Vec<WorkItem> {
        self.groups(&Shown::of(self.main.read(cx)))
            .into_iter()
            .flat_map(|g| g.1)
            .collect()
    }

    fn highlighted_item(&self, cx: &App) -> Option<WorkItem> {
        self.rows(cx)
            .into_iter()
            .find(|i| Some(&i.id) == self.highlighted.as_ref())
    }

    fn show(&mut self, section: usize, cx: &mut Context<Self>) {
        self.section = section;
        self.failing_only = false;
        self.highlighted = None;
        self.scroll = ScrollHandle::new();
        cx.notify();
    }

    fn toggle_failing(&mut self, cx: &mut Context<Self>) {
        if failing(self.main.read(cx)).is_empty() {
            return;
        }
        self.failing_only = !self.failing_only;
        self.highlighted = None;
        self.scroll = ScrollHandle::new();
        cx.notify();
    }

    fn step(&mut self, by: isize, cx: &mut Context<Self>) {
        let rows = self.rows(cx);
        if rows.is_empty() {
            return;
        }
        let current = rows
            .iter()
            .position(|i| Some(&i.id) == self.highlighted.as_ref());
        let next = match current {
            Some(at) => (at as isize + by).clamp(0, rows.len() as isize - 1) as usize,
            None if by > 0 => 0,
            None => rows.len() - 1,
        };
        self.highlighted = Some(rows[next].id.clone());
        cx.notify();
    }

    /// Does something with the main window, and leaves the panel.
    fn hand_over(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
        act: impl FnOnce(&mut Main, &mut Context<Main>) + 'static,
    ) {
        let (main, handle) = (self.main.clone(), self.window);
        window.remove_window();
        cx.defer(move |cx| {
            cx.activate(true);
            let _ = handle.update(cx, |_, window, cx| {
                window.activate_window();
                main.update(cx, |main, cx| {
                    act(main, cx);
                    cx.notify();
                });
            });
        });
    }

    /// Points the main window at a pull request, in the list it was picked from.
    fn reveal(&mut self, item: WorkItem, window: &mut Window, cx: &mut Context<Self>) {
        let failing_shown = self.shows_failing(&Shown::of(self.main.read(cx)));
        let filter = if failing_shown {
            let main = self.main.read(cx);
            LISTS
                .iter()
                .find(|l| items(main, l.0).iter().any(|i| i.id == item.id))
                .map_or(LISTS[self.section].0, |l| l.0)
        } else {
            LISTS[self.section].0
        };
        self.hand_over(window, cx, move |main, cx| {
            main.settings_open = false;
            main.sheet = None;
            main.show(Selection::Pulls(filter), cx);
            main.location.pr_state = PrState::Open;
            main.location.pr_repo = None;
            main.collapsed.remove(&item.repo);
            main.select(Route::Item(Box::new(item)), cx);
        });
    }

    fn open_in_browser(&mut self, item: &WorkItem, window: &mut Window, cx: &mut Context<Self>) {
        cx.open_url(&item.url);
        window.remove_window();
    }

    fn copy_link(&mut self, item: &WorkItem, cx: &mut Context<Self>) {
        cx.write_to_clipboard(ClipboardItem::new_string(item.url.clone()));
        let id = item.id.clone();
        self.copied = Some(id.clone());
        cx.spawn(async move |this, cx| {
            cx.background_executor()
                .timer(Duration::from_millis(1500))
                .await;
            let _ = this.update(cx, |this, cx| {
                if this.copied.as_ref() == Some(&id) {
                    this.copied = None;
                    cx.notify();
                }
            });
        })
        .detach();
        cx.notify();
    }

    fn refresh(&mut self, cx: &mut Context<Self>) {
        self.main.update(cx, |main, cx| {
            main.refresh(true, cx);
            cx.notify();
        });
    }

    fn settings(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.hand_over(window, cx, |main, _| main.settings_open = true);
    }

    fn open_app(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.hand_over(window, cx, |_, _| {});
    }

    fn key(&mut self, event: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let command = event.keystroke.modifiers.platform;
        match event.keystroke.key.as_str() {
            "up" => self.step(-1, cx),
            "down" => self.step(1, cx),
            "left" => self.show((self.section + 2) % 3, cx),
            "right" => self.show((self.section + 1) % 3, cx),
            "escape" => window.remove_window(),
            "enter" => {
                let Some(item) = self.highlighted_item(cx) else {
                    return;
                };
                if command {
                    self.open_in_browser(&item, window, cx);
                } else {
                    self.reveal(item, window, cx);
                }
            }
            "1" if command => self.show(0, cx),
            "2" if command => self.show(1, cx),
            "3" if command => self.show(2, cx),
            "4" if command => self.toggle_failing(cx),
            "o" if command => self.open_app(window, cx),
            "c" if command => {
                let Some(item) = self.highlighted_item(cx) else {
                    return;
                };
                self.copy_link(&item, cx);
            }
            _ => return,
        }
        cx.stop_propagation();
    }

    fn press(
        &self,
        id: impl Into<ElementId>,
        cx: &mut Context<Self>,
        act: impl Fn(&mut Self, &mut Window, &mut Context<Self>) + 'static,
    ) -> Stateful<Div> {
        div()
            .id(id)
            .role(Role::Button)
            .cursor_pointer()
            .on_click(cx.listener(move |this, _, window, cx| {
                cx.stop_propagation();
                act(this, window, cx);
            }))
    }

    fn square(
        &self,
        id: &'static str,
        image: &'static str,
        name: &'static str,
        cx: &mut Context<Self>,
        act: impl Fn(&mut Self, &mut Window, &mut Context<Self>) + 'static,
    ) -> Stateful<Div> {
        let t = th();
        self.press(id, cx, act)
            .aria_label(name)
            .flex()
            .flex_none()
            .items_center()
            .justify_center()
            .size(px(24.))
            .rounded(px(6.))
            .hover(|d| d.bg(rgba(t.raise_3)))
            .child(icon(image, 13., t.text_2))
    }

    fn header(&mut self, cx: &mut Context<Self>) -> Div {
        let t = th();
        let main = self.main.read(cx);
        let signed_in = main.signed_in;
        let refreshing = main.refreshing;
        let viewer = main.store.viewer.clone();
        let demo = main.demo;
        let updated = main.refreshed_at;
        let name = if signed_in {
            viewer.as_ref().map_or("Connecting…".to_string(), |v| {
                v.name.clone().unwrap_or_else(|| v.login.clone())
            })
        } else {
            "PRimeRust".to_string()
        };
        let mut parts = Vec::new();
        if !signed_in {
            parts.push("Not connected".to_string());
        } else {
            if let Some(viewer) = &viewer {
                parts.push(format!("@{}", viewer.login));
            }
            if demo {
                parts.push("demo".into());
            }
            match updated {
                Some(date) if (Utc::now() - date).num_seconds() < 60 => {
                    parts.push("updated just now".into())
                }
                Some(date) => parts.push(format!("updated {}", ago(Some(date)))),
                None if refreshing => parts.push("updating…".into()),
                None => {}
            }
        }
        let login = viewer.map(|v| v.login).unwrap_or_default();
        let picture = self.main.update(cx, |main, cx| main.picture(&login, cx));
        let avatar = div()
            .flex_none()
            .size(px(32.))
            .rounded_full()
            .overflow_hidden()
            .map(|d| match picture {
                Some(image) => d.child(img(image).size_full().rounded_full()),
                None => d
                    .flex()
                    .items_center()
                    .justify_center()
                    .bg(rgba(t.raise_3))
                    .font_weight(FontWeight::SEMIBOLD)
                    .child(if signed_in {
                        login.chars().take(1).collect::<String>().to_uppercase()
                    } else {
                        "PR".into()
                    }),
            });
        div()
            .flex()
            .flex_none()
            .items_center()
            .gap(px(10.))
            .px(px(14.))
            .py(px(12.))
            .child(avatar)
            .child(
                div()
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_w_0()
                    .child(
                        div()
                            .truncate()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(name),
                    )
                    .child(faint(parts.join(" · ")).truncate()),
            )
            .when(signed_in, |d| {
                if refreshing {
                    d.child(spinner(t.text_3))
                } else {
                    d.child(self.square(
                        "panel-refresh",
                        "restart",
                        "Refresh (⌘R)",
                        cx,
                        |this, _, cx| this.refresh(cx),
                    ))
                }
            })
    }

    fn switcher(&self, shown: &Shown, cx: &mut Context<Self>) -> Div {
        let t = th();
        let failed = shown.failing.len();
        let only = self.shows_failing(shown);
        let counts = shown.totals;
        let cards = LISTS.iter().enumerate().map(|(index, list)| {
            let on = !only && self.section == index;
            self.press(("section", index), cx, move |this, _, cx| {
                this.show(index, cx)
            })
            .flex()
            .flex_col()
            .flex_1()
            .px(px(10.))
            .py(px(7.))
            .rounded(px(11.))
            .border_1()
            .border_color(rgba(if on { t.line_2 } else { t.line }))
            .when(on, |d| d.bg(rgba(t.raise_3)))
            .child(
                div()
                    .font_family("Inter Display")
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_size(px(19.))
                    .child(counts[index].to_string()),
            )
            .child(faint(list.1))
        });
        div()
            .flex()
            .flex_col()
            .flex_none()
            .gap(px(8.))
            .px(px(12.))
            .pb(px(10.))
            .child(div().flex().gap(px(8.)).children(cards))
            .when(failed > 0, |d| {
                let text = if failed == 1 {
                    "1 pull request has failing checks".to_string()
                } else {
                    format!("{failed} pull requests have failing checks")
                };
                d.child(
                    self.press("failing", cx, |this, _, cx| this.toggle_failing(cx))
                        .flex()
                        .items_center()
                        .gap(px(8.))
                        .px(px(10.))
                        .py(px(6.))
                        .rounded(px(9.))
                        .bg(rgba(t.red << 8 | if only { 0x38 } else { 0x1c }))
                        .child(icon("warning", 13., t.red))
                        .child(div().flex_1().child(text))
                        .when(only, |d| d.child(icon("close", 12., t.text_2))),
                )
            })
    }

    fn row(&self, item: WorkItem, index: usize, cx: &mut Context<Self>) -> Stateful<Div> {
        let t = th();
        let highlighted = self.highlighted.as_ref() == Some(&item.id);
        let copied = self.copied.as_ref() == Some(&item.id);
        let id = item.id.clone();
        let under = format!(
            "#{} · {} · {}",
            item.number,
            item.author,
            ago(item.updated_at)
        );
        let checks = match item.ci {
            CiStatus::Success => Some(chip("Passed", Some(t.green))),
            CiStatus::Failure => Some(chip("Failing", Some(t.red))),
            CiStatus::Pending => Some(chip("Running", Some(t.amber))),
            CiStatus::None => None,
        };
        let review = match item.review {
            ReviewStatus::Approved => Some(chip("Approved", Some(t.green))),
            ReviewStatus::ChangesRequested => Some(chip("Changes requested", Some(t.red))),
            ReviewStatus::ReviewRequired => Some(chip("Review required", Some(t.amber))),
            ReviewStatus::None => None,
        };
        let (pressed, linked, browsed) = (item.clone(), item.clone(), item.clone());
        self.press(("panel-row", index), cx, move |this, window, cx| {
            this.reveal(pressed.clone(), window, cx)
        })
        .aria_label(SharedString::from(format!("{} {under}", item.title)))
        .on_mouse_move(cx.listener(move |this, _, _, cx| {
            if this.highlighted.as_ref() != Some(&id) {
                this.highlighted = Some(id.clone());
                cx.notify();
            }
        }))
        .flex()
        .gap(px(9.))
        .px(px(10.))
        .py(px(7.))
        .rounded(px(9.))
        .when(highlighted, |d| d.bg(rgba(t.raise_2)))
        .child(div().pt(px(2.)).child(item_icon(&item)))
        .child(
            div()
                .flex()
                .flex_col()
                .flex_1()
                .min_w_0()
                .gap(px(2.))
                .child(
                    div()
                        .truncate()
                        .font_weight(FontWeight::MEDIUM)
                        .child(item.title.clone()),
                )
                .child(faint(under).truncate())
                .child(
                    div()
                        .flex()
                        .gap(px(5.))
                        .when(item.is_draft, |d| d.child(chip("Draft", None)))
                        .children(checks)
                        .children(review),
                ),
        )
        .when(highlighted || copied, |d| {
            d.child(
                div()
                    .flex()
                    .flex_none()
                    .gap(px(2.))
                    .child(self.square(
                        "panel-copy",
                        if copied { "check" } else { "copy" },
                        "Copy link (⌘C)",
                        cx,
                        move |this, _, cx| this.copy_link(&linked, cx),
                    ))
                    .child(self.square(
                        "panel-web",
                        "open",
                        "Open in browser (⌘↩)",
                        cx,
                        move |this, window, cx| this.open_in_browser(&browsed, window, cx),
                    )),
            )
        })
    }

    fn placeholder(image: &str, head: &str, text: &str) -> Div {
        empty(image, head, text).flex_none().h(px(220.))
    }

    fn list(&self, shown: &Shown, cx: &mut Context<Self>) -> AnyElement {
        let groups = self.groups(shown);
        if groups.is_empty() {
            let list = LISTS[self.section];
            return Self::placeholder("check", list.2, list.3).into_any_element();
        }
        let loaded = shown.lists[self.section].len();
        let total = shown.totals[self.section];
        let more = !self.shows_failing(shown) && total > loaded;
        let mut body = div()
            .id("panel-list")
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .gap(px(10.))
            .px(px(12.))
            .pb(px(10.))
            .overflow_y_scroll()
            .track_scroll(&self.scroll);
        let mut index = 0;
        for (repo, group) in groups {
            let mut card = card().flex_none().p(px(3.));
            let many = group.len();
            for item in group {
                card = card.child(self.row(item, index, cx));
                index += 1;
            }
            body = body.child(
                div()
                    .flex()
                    .flex_col()
                    .flex_none()
                    .gap(px(5.))
                    .child(
                        div()
                            .flex()
                            .gap(px(6.))
                            .px(px(4.))
                            .child(faint(repo).font_weight(FontWeight::SEMIBOLD))
                            .child(faint(many.to_string())),
                    )
                    .child(card),
            );
        }
        if more {
            body = body.child(faint(format!(
                "{loaded} of {total} shown. Load more in PRimeRust."
            )));
        }
        body.into_any_element()
    }

    fn footer(&self, cx: &mut Context<Self>) -> Div {
        let t = th();
        let button = |this: &Self,
                      id: &'static str,
                      image: &'static str,
                      name: &'static str,
                      cx: &mut Context<Self>,
                      act: fn(&mut Self, &mut Window, &mut Context<Self>)| {
            this.press(id, cx, act)
                .flex()
                .items_center()
                .gap(px(6.))
                .h(px(28.))
                .px(px(9.))
                .rounded(px(7.))
                .hover(|d| d.bg(rgba(t.raise_2)))
                .child(icon(image, 13., t.text_2))
                .child(name)
        };
        div()
            .flex()
            .flex_none()
            .gap(px(4.))
            .p(px(8.))
            .border_t_1()
            .border_color(rgba(t.line))
            .child(button(
                self,
                "panel-open",
                "open",
                "Open PRimeRust",
                cx,
                Self::open_app,
            ))
            .child(div().flex_1())
            .child(button(
                self,
                "panel-settings",
                "gear",
                "Settings",
                cx,
                Self::settings,
            ))
            .child(button(
                self,
                "panel-quit",
                "close",
                "Quit",
                cx,
                |_, _, cx| cx.quit(),
            ))
    }
}

impl Render for Panel {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        let header = self.header(cx);
        let main = self.main.read(cx);
        let shown = Shown::of(main);
        let signed_in = main.signed_in;
        let loading = main.refreshed_at.is_none() && !main.demo;
        let refreshing = main.refreshing;
        let mut body = Vec::new();
        let limit = main.client.as_ref().and_then(|c| {
            c.rate_status()
                .limit(&[Resource::Core, Resource::Graphql], Utc::now())
        });
        let banner = main.banner.clone();
        let height = if !signed_in {
            body.push(
                Self::placeholder(
                    "gear",
                    "Connect your GitHub account",
                    "Sign in to PRimeRust to see your pull requests here.",
                )
                .into_any_element(),
            );
            330.
        } else if loading {
            body.push(match (limit, banner) {
                (Some(limit), _) => {
                    Self::placeholder("warning", "GitHub rate limit reached", &limit.message())
                        .into_any_element()
                }
                (None, Some(error)) if !refreshing => {
                    Self::placeholder("warning", "Couldn’t load pull requests", &error)
                        .into_any_element()
                }
                _ => busy().h(px(220.)).into_any_element(),
            });
            330.
        } else {
            body.push(self.switcher(&shown, cx).into_any_element());
            let note = limit
                .map(|l| format!("Rate limit reached. Next try {}.", rate::when(l.until)))
                .or(banner);
            let noted = note.is_some();
            if let Some(note) = note {
                body.push(problem(&note).mx(px(12.)).mb(px(10.)).into_any_element());
            }
            body.push(self.list(&shown, cx));
            let groups = self.groups(&shown);
            let rows: usize = groups.iter().map(|g| g.1.len()).sum();
            let list = if rows == 0 {
                220.
            } else {
                (rows as f32 * 76. + groups.len() as f32 * 43. + 10.).clamp(100., 460.)
            };
            let extra = if shown.failing.is_empty() { 0. } else { 40. };
            190. + extra + list + if noted { 56. } else { 0. }
        };
        if (window.viewport_size().height - px(height)).abs() > px(1.) {
            window.resize(size(px(WIDTH), px(height)));
        }
        div()
            .size_full()
            .flex()
            .flex_col()
            .overflow_hidden()
            .rounded(px(14.))
            .bg(rgb(t.page))
            .border_1()
            .border_color(rgba(t.line_2))
            .font_family("Inter")
            .text_size(px(13.))
            .text_color(rgb(t.text))
            .track_focus(&self.focus)
            .on_key_down(cx.listener(Self::key))
            .on_action(cx.listener(|this, _: &Refresh, _, cx| this.refresh(cx)))
            .on_action(cx.listener(|this, _: &OpenSettings, window, cx| this.settings(window, cx)))
            .child(header)
            .child(div().flex().flex_col().flex_1().min_h_0().children(body))
            .child(self.footer(cx))
    }
}

/// Opens the panel under the menu bar icon, whose left edge and width are given in points.
pub fn open(
    main: Entity<Main>,
    main_window: AnyWindowHandle,
    at: (f32, f32),
    cx: &mut App,
) -> Task<Option<AnyWindowHandle>> {
    let (left, width) = at;
    let screen = cx.primary_display().map(|d| d.bounds());
    let mut x = left + width / 2. - WIDTH / 2.;
    if let Some(screen) = screen {
        let right = f32::from(screen.origin.x + screen.size.width) - 8.;
        x = x.min(right - WIDTH).max(f32::from(screen.origin.x) + 8.);
    }
    let options = WindowOptions {
        window_bounds: Some(WindowBounds::Windowed(Bounds::new(
            point(px(x), px(30.)),
            size(px(WIDTH), px(520.)),
        ))),
        titlebar: None,
        kind: WindowKind::PopUp,
        is_movable: false,
        show: false,
        window_background: WindowBackgroundAppearance::Transparent,
        ..Default::default()
    };
    let made = gpui_kit::open_window(options, cx, move |window, cx| {
        cx.new(|cx| Panel::new(main, main_window, window, cx))
    });
    cx.spawn(async move |cx| {
        let (window, _) = made.await.ok()?;
        let _ = window.update(cx, |_, window, _| {
            crate::mac::stays_when_hidden(window);
            window.activate_window();
        });
        Some(window)
    })
}
