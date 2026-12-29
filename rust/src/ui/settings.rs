//! The settings: the pages down the side, the chosen page's cards, and what is on it.

use super::controls::*;
use super::theme::{self, th};
use crate::app::Main;
use crate::persist::Appearance;
use crate::update;
use gpui_kit::component::input::Input;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;

const INTERVALS: [(u64, &str); 4] = [
    (60, "1 min"),
    (120, "2 min"),
    (300, "5 min"),
    (900, "15 min"),
];

struct Page {
    /// What `settings_tab` holds while it is shown.
    tab: u8,
    group: &'static str,
    name: &'static str,
    icon: &'static str,
    /// What the search looks through, besides the name.
    holds: &'static str,
}

const PAGES: [Page; 4] = [
    Page {
        tab: 0,
        group: "APP",
        name: "General",
        icon: "gear",
        holds: "behaviour refresh notifications open at login appearance theme light dark",
    },
    Page {
        tab: 1,
        group: "APP",
        name: "Account",
        icon: "user",
        holds: "github signed in sign out stay signed in",
    },
    Page {
        tab: 2,
        group: "MORE",
        name: "Updates",
        icon: "download",
        holds: "check for updates automatically version release notes install",
    },
    Page {
        tab: 3,
        group: "MORE",
        name: "About",
        icon: "list",
        holds: "version source code licence",
    },
];

struct Section {
    name: &'static str,
    note: &'static str,
    rows: Vec<Div>,
}

/// One setting of a card: its name, what it does, and its controls.
fn row(name: impl Into<SharedString>, note: impl Into<SharedString>, control: Div) -> Div {
    let note: SharedString = note.into();
    div()
        .flex()
        .items_center()
        .gap(px(12.))
        .min_h(px(58.))
        .px(px(16.))
        .py(px(10.))
        .border_t_1()
        .border_color(rgba(th().line))
        .child(
            div()
                .flex()
                .flex_col()
                .flex_1()
                .min_w_0()
                .gap(px(2.))
                .child(div().font_weight(FontWeight::SEMIBOLD).child(name.into()))
                .when(!note.is_empty(), |d| d.child(muted(note))),
        )
        .child(control.flex().flex_none().items_center().gap(px(8.)))
}

fn section_card(section: Section) -> Div {
    card()
        .flex_none()
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(2.))
                .px(px(16.))
                .py(px(14.))
                .child(div().font_weight(FontWeight::BOLD).child(section.name))
                .child(muted(section.note)),
        )
        .children(section.rows)
}

impl Main {
    pub(super) fn settings_window(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = th();
        let query = self
            .fields
            .filter_settings
            .read(cx)
            .value()
            .trim()
            .to_lowercase();
        let found: Vec<&Page> = PAGES
            .iter()
            .filter(|p| p.name.to_lowercase().contains(&query) || p.holds.contains(&query))
            .collect();
        // A search shows the first page it finds, unless the chosen one is among them.
        let page = found
            .iter()
            .find(|p| p.tab == self.settings_tab)
            .or(found.first())
            .map_or(&PAGES[usize::from(self.settings_tab).min(3)], |p| *p);

        let mut groups: Vec<AnyElement> = Vec::new();
        let mut group = "";
        for entry in &found {
            if entry.group != group {
                group = entry.group;
                groups.push(label(group).into_any_element());
            }
            let tab = entry.tab;
            let chosen = tab == page.tab;
            groups.push(
                self.pressable(
                    ("settings-page", usize::from(tab)),
                    cx,
                    move |this, _, _| {
                        this.settings_tab = tab;
                        this.settings_scroll.set_offset(point(px(0.), px(0.)));
                    },
                )
                .aria_label(entry.name)
                .flex()
                .flex_none()
                .items_center()
                .gap(px(10.))
                .h(px(34.))
                .px(px(12.))
                .rounded(px(9.))
                .font_weight(FontWeight::SEMIBOLD)
                .when(chosen, |d| d.bg(rgba(t.raise_2)))
                .hover(|d| d.bg(rgba(t.raise_2)))
                .child(icon(entry.icon, 14., t.text_2))
                .child(entry.name)
                .into_any_element(),
            );
        }
        if found.is_empty() {
            groups.push(
                div()
                    .px(px(12.))
                    .child(faint("No setting matches."))
                    .into_any_element(),
            );
        }
        let side = div()
            .flex()
            .flex_col()
            .flex_none()
            .w(px(220.))
            .p(px(12.))
            .gap(px(2.))
            .border_r_1()
            .border_color(rgba(t.line))
            .child(
                div()
                    .pb(px(4.))
                    .child(Input::new(&self.fields.filter_settings)),
            )
            .children(groups);

        let sections = self.settings_sections(page.tab, cx);
        let names: Vec<&'static str> = sections.iter().map(|s| s.name).collect();
        let contents = (window.viewport_size().width >= px(1100.)).then(|| {
            let links: Vec<_> = names
                .iter()
                .enumerate()
                .map(|(index, &name)| {
                    self.pressable(("on-this-page", index), cx, move |this, _, _| {
                        this.settings_scroll.scroll_to_item(index);
                    })
                    .py(px(5.))
                    .text_color(rgb(t.text_2))
                    .hover(|d| d.text_color(rgb(t.text)))
                    .child(name)
                })
                .collect();
            div()
                .flex()
                .flex_col()
                .flex_none()
                .w(px(200.))
                .pt(px(24.))
                .pr(px(16.))
                .child(
                    div()
                        .pb(px(4.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .child("On this page"),
                )
                .children(links)
        });

        let close = self.button(
            "close-settings",
            Btn::square("close", "Close (Esc)"),
            cx,
            |this, _, _| this.settings_open = false,
        );
        let head = div()
            .flex()
            .flex_none()
            .items_center()
            .h(px(56.))
            .pl(px(20.))
            .pr(px(14.))
            .border_b_1()
            .border_color(rgba(t.line))
            .child(div().flex_1().child(title(page.name)))
            .child(close);
        let cards = div()
            .id("settings-scroll")
            .track_scroll(&self.settings_scroll)
            .overflow_y_scroll()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .min_h_0()
            .p(px(20.))
            .gap(px(14.))
            .children(sections.into_iter().map(section_card));
        let main = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .min_h_0()
            .child(head)
            .child(
                div()
                    .flex()
                    .flex_1()
                    .min_h_0()
                    .child(cards)
                    .children(contents),
            );

        div()
            .absolute()
            .top_0()
            .left_0()
            .size_full()
            // Clear of the window's close, minimize and zoom buttons.
            .pt(px(40.))
            .px(px(14.))
            .pb(px(14.))
            .flex()
            .justify_center()
            .bg(rgba(0x00000066))
            .occlude()
            .child(
                div()
                    .flex()
                    .w_full()
                    .max_w(px(1240.))
                    .h_full()
                    .overflow_hidden()
                    .rounded(px(14.))
                    .bg(rgb(t.page))
                    .border_1()
                    .border_color(rgba(t.line_2))
                    .shadow_lg()
                    .child(side)
                    .child(main),
            )
            .into_any_element()
    }

    /// The cards of a page.
    fn settings_sections(&mut self, tab: u8, cx: &mut Context<Self>) -> Vec<Section> {
        let settings = self.settings.clone();
        let on_off = |on: bool| if on { "On" } else { "Off" };
        match tab {
            0 => {
                let interval = self.segments(
                    "interval",
                    &INTERVALS,
                    settings.refresh_seconds,
                    cx,
                    |this, seconds, _, _| {
                        this.settings.refresh_seconds = seconds;
                        this.save_settings();
                    },
                );
                let notifications = self.button(
                    "notify",
                    Btn::new(on_off(settings.notifications)).on(settings.notifications),
                    cx,
                    |this, _, _| {
                        this.settings.notifications = !this.settings.notifications;
                        this.save_settings();
                    },
                );
                let at_login = crate::mac::opens_at_login();
                let login = self.button(
                    "at-login",
                    Btn::new(on_off(at_login)).on(at_login),
                    cx,
                    move |this, _, _| {
                        if let Err(message) = crate::mac::set_open_at_login(!at_login) {
                            this.banner = Some(message);
                        }
                    },
                );
                let appearance = self.segments(
                    "appearance",
                    &[
                        (Appearance::System, "System"),
                        (Appearance::Light, "Light"),
                        (Appearance::Dark, "Dark"),
                    ],
                    settings.appearance,
                    cx,
                    |this, chosen, window, cx| {
                        this.settings.appearance = chosen;
                        this.save_settings();
                        theme::follow(chosen, window, cx);
                    },
                );
                vec![
                    Section {
                        name: "Behaviour",
                        note: "How the app keeps up with GitHub.",
                        rows: vec![
                            row(
                                "Refresh every",
                                "How often lists are read again.",
                                div().child(interval),
                            ),
                            row(
                                "Notifications",
                                "Tells you of new activity.",
                                div().child(notifications),
                            ),
                            row(
                                "Open at login",
                                crate::mac::login_note(),
                                div().child(login),
                            ),
                        ],
                    },
                    Section {
                        name: "Appearance",
                        note: "How the window looks.",
                        rows: vec![row(
                            "Theme",
                            "System follows the Mac.",
                            div().child(appearance),
                        )],
                    },
                ]
            }
            1 => {
                let account = self.store.viewer.as_ref().map_or_else(
                    || "Not signed in".to_string(),
                    |v| format!("Signed in as {}", v.login),
                );
                let sign_out = self.signed_in.then(|| {
                    let text = if self.demo { "Leave demo" } else { "Sign out" };
                    self.button("sign-out", Btn::new(text).danger(), cx, |this, _, _| {
                        this.settings_open = false;
                        this.sign_out(None);
                        this.starting = false;
                    })
                });
                let stay = self.button(
                    "stay-settings",
                    Btn::new(on_off(self.remember)).on(self.remember),
                    cx,
                    |this, _, _| this.set_remember(!this.remember),
                );
                vec![Section {
                    name: "GitHub account",
                    note: "Who the app reads and writes as.",
                    rows: vec![
                        row(account, "", div().children(sign_out)),
                        row(
                            "Stay signed in",
                            "Keeps the sign-in on this Mac.",
                            div().child(stay),
                        ),
                    ],
                }]
            }
            2 => {
                let automatic = self.button(
                    "auto-update",
                    Btn::new(on_off(settings.automatic_updates)).on(settings.automatic_updates),
                    cx,
                    |this, _, _| {
                        this.settings.automatic_updates = !this.settings.automatic_updates;
                        this.save_settings();
                    },
                );
                let check = self.button(
                    "check",
                    Btn::new("Check now")
                        .icon("restart")
                        .busy(self.updater.busy()),
                    cx,
                    |this, _, cx| this.check_for_updates(false, cx),
                );
                let install = matches!(self.updater, update::State::Available(_)).then(|| {
                    self.button(
                        "install-settings",
                        Btn::new("Install and Relaunch").primary(),
                        cx,
                        |this, _, cx| this.install_update(cx),
                    )
                });
                let notes = match &self.updater {
                    update::State::Available(found) => {
                        let page = found.page.clone();
                        Some(self.button(
                            "release-notes",
                            Btn::new("Release Notes").icon("open"),
                            cx,
                            move |_, _, cx| cx.open_url(&page),
                        ))
                    }
                    _ => None,
                };
                vec![Section {
                    name: "Updates",
                    note: "New releases of the app.",
                    rows: vec![
                        row(
                            "Check for updates automatically",
                            "",
                            div().child(automatic),
                        ),
                        row(
                            format!("Version {}", update::VERSION),
                            self.updater.label(),
                            div().child(check).children(notes).children(install),
                        ),
                    ],
                }]
            }
            _ => {
                let source = self.button(
                    "source",
                    Btn::new("Open on GitHub").icon("open"),
                    cx,
                    |_, _, cx| cx.open_url("https://github.com/ahadbukhari/PRimeRust"),
                );
                vec![Section {
                    name: "PRimeRust",
                    note: "GitHub, in one Mac app.",
                    rows: vec![
                        row(format!("Version {}", update::VERSION), "", div()),
                        row(
                            "Source code",
                            "github.com/ahadbukhari/PRimeRust",
                            div().child(source),
                        ),
                    ],
                }]
            }
        }
    }
}
