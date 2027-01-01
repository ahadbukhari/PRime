//! The window: the bar along the top, the repository list, the page and what was picked from it.

mod admin;
mod checkout;
mod commits;
mod community;
mod controls;
mod conversation;
mod detail;
mod diffview;
mod form;
mod graph;
mod lists;
mod manage;
mod menubar;
mod merging;
mod nav;
mod pages;
mod planning;
mod quick;
mod repo;
mod repotools;
mod settings;
mod setup;
mod sheets;
mod theme;
mod tools;

pub use diffview::DiffPane;
pub use quick::QuickPanel;
pub use sheets::Sheet;

use crate::app::state::{Area, Route, Selection};
use crate::app::Main;
use controls::*;
use gpui_kit::component::input::{InputEvent, InputState, TextareaState};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::borrow::Cow;
use std::time::Duration;
use theme::th;

const FONTS: [&[u8]; 5] = [
    include_bytes!("../../assets/fonts/Inter-Regular.ttf"),
    include_bytes!("../../assets/fonts/Inter-Medium.ttf"),
    include_bytes!("../../assets/fonts/Inter-SemiBold.ttf"),
    include_bytes!("../../assets/fonts/Inter-Bold.ttf"),
    include_bytes!("../../assets/fonts/InterDisplay-SemiBold.ttf"),
];

actions!(
    primerust,
    [
        Quit,
        CheckForUpdates,
        Minimize,
        CloseWindow,
        QuickOpen,
        Refresh,
        Back,
        Forward,
        NewPullRequest,
        NewIssue,
        OpenSettings
    ]
);

/// The text fields that stay between pictures.
pub struct Fields {
    pub search: Entity<InputState>,
    pub server: Entity<InputState>,
    pub token: Entity<InputState>,
    /// The comment under a conversation.
    pub comment: Entity<TextareaState>,
    /// A reply to a thread, or a comment on lines of a diff.
    pub reply: Entity<TextareaState>,
    pub quick: Entity<InputState>,
    pub filter_files: Entity<InputState>,
    /// The repository list's filter.
    pub filter_repos: Entity<InputState>,
    pub filter_settings: Entity<InputState>,
    /// The filters of a repository's Pull Requests and Issues tabs.
    filter_source: Option<(String, bool)>,
    pub author: Entity<InputState>,
    pub assignee: Entity<InputState>,
    pub label: Entity<InputState>,
}

impl Fields {
    pub fn new(window: &mut Window, cx: &mut Context<Main>) -> Self {
        let line = |hint: &'static str, window: &mut Window, cx: &mut Context<Main>| {
            cx.new(|cx| InputState::new(window, cx).placeholder(hint))
        };
        Self {
            search: line("Search (⌘F)", window, cx),
            server: line("Enterprise hostname (blank for github.com)", window, cx),
            token: cx.new(|cx| {
                InputState::new(window, cx)
                    .placeholder("ghp_…")
                    .masked(true)
            }),
            comment: cx
                .new(|cx| TextareaState::new(window, cx).placeholder("Leave a comment (Markdown)")),
            reply: cx.new(|cx| TextareaState::new(window, cx).placeholder("Write a comment")),
            quick: line("Search or type > for commands…", window, cx),
            filter_files: line("Filter files", window, cx),
            filter_repos: line("Filter repositories", window, cx),
            filter_settings: line("Find a setting", window, cx),
            filter_source: None,
            author: line("Author", window, cx),
            assignee: line("Assignee", window, cx),
            label: line("Label", window, cx),
        }
    }
}

pub fn set_text(field: &Entity<InputState>, value: &str, window: &mut Window, cx: &mut App) {
    let value = value.to_string();
    field.update(cx, |f, cx| f.set_value(value, window, cx));
}

pub fn set_area(field: &Entity<TextareaState>, value: &str, window: &mut Window, cx: &mut App) {
    let value = value.to_string();
    field.update(cx, |f, cx| f.set_value(value, window, cx));
}

impl Main {
    pub fn subscribe(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        for field in [
            &self.fields.search,
            &self.fields.filter_files,
            &self.fields.filter_repos,
            &self.fields.filter_settings,
        ] {
            cx.subscribe_in(field, window, |_, _, event, _, cx| {
                if matches!(event, InputEvent::Change) {
                    cx.notify();
                }
            })
            .detach();
        }
        cx.subscribe_in(&self.fields.token, window, |this, state, event, _, cx| {
            if matches!(event, InputEvent::PressEnter { .. }) {
                let token = state.read(cx).value().to_string();
                this.connect_token(&token, cx);
                cx.notify();
            }
        })
        .detach();
        cx.subscribe_in(
            &self.fields.quick,
            window,
            |this, state, event, window, cx| match event {
                InputEvent::Change => {
                    let text = state.read(cx).value().to_string();
                    this.quick_typed(text, cx);
                }
                InputEvent::PressEnter { .. } => this.quick_choose(window, cx),
                _ => {}
            },
        )
        .detach();
        cx.observe(&self.fields.comment, |this, field, cx| {
            if !this.diff.item.is_empty() && this.signed_in {
                this.save_note(
                    format!("comment:{}", this.diff.item),
                    String::new(),
                    field.read(cx).value().to_string(),
                );
            }
        })
        .detach();
        cx.observe_window_appearance(window, |this, window, cx| {
            theme::follow(this.settings.appearance, window, cx);
            cx.notify();
        })
        .detach();

        // Acts on what was pressed in the menu bar or a notification, and keeps the counts in step.
        cx.spawn_in(window, async move |this, cx| {
            let mut bar = None;
            let mut shown = None;
            let mut panel: Option<AnyWindowHandle> = None;
            let (opening, panels) = std::sync::mpsc::channel();
            loop {
                cx.background_executor()
                    .timer(Duration::from_millis(100))
                    .await;
                let alive = this.update_in(cx, |this, window, cx| {
                    while let Ok(window) = panels.try_recv() {
                        panel = window;
                    }
                    for press in crate::mac::pressed() {
                        match press {
                            crate::mac::Press::Panel(left, width) => {
                                let scale = f64::from(window.scale_factor());
                                let at = ((left / scale) as f32, (width / scale) as f32);
                                let main = cx.entity();
                                let main_window = window.window_handle();
                                let open = panel.take();
                                let opened = opening.clone();
                                // The panel reads this view, so it is made once this is done.
                                cx.defer(move |cx| {
                                    let closed = open.is_some_and(|p| {
                                        p.update(cx, |_, w, _| w.remove_window()).is_ok()
                                    });
                                    if !closed {
                                        let made = menubar::open(main, main_window, at, cx);
                                        cx.spawn(async move |_| {
                                            let window = made.await;
                                            let _ = opened.send(window);
                                        })
                                        .detach();
                                    }
                                });
                            }
                            crate::mac::Press::Open(url) => {
                                cx.activate(true);
                                window.activate_window();
                                this.open_address(&url, cx);
                            }
                        }
                    }
                    if bar.is_none() {
                        bar = crate::mac::MenuBar::new();
                    }
                    let title = menubar::status_title(this);
                    if let (Some(bar), true) = (&bar, shown.as_ref() != Some(&title)) {
                        bar.update(&title);
                        shown = Some(title);
                    }
                });
                if alive.is_err() {
                    break;
                }
            }
        })
        .detach();
    }

    /// Shows what a github.com address points at, here if it is loaded or can be read.
    pub fn open_address(&mut self, url: &str, cx: &mut Context<Self>) {
        let Some(reference) = crate::quick::Reference::parse(url, None).filter(|_| self.signed_in)
        else {
            cx.open_url(url);
            return;
        };
        let (Some(number), Some(kind)) = (reference.number, reference.kind) else {
            cx.open_url(url);
            return;
        };
        let repo = reference.repo();
        if let Some(item) = self
            .store
            .loaded_items()
            .into_iter()
            .find(|i| reference.matches(i))
        {
            return self.open(Route::Item(Box::new(item)), cx);
        }
        let fallback = url.to_string();
        self.fetch(
            cx,
            move |c| c.item(kind, number, &repo),
            move |this, result, cx| match result {
                Ok(item) => this.open(Route::Item(Box::new(item)), cx),
                Err(_) => cx.open_url(&fallback),
            },
        );
    }

    fn key(&mut self, event: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let key = event.keystroke.key.as_str();
        let command = event.keystroke.modifiers.platform;
        if self.quick.is_some() {
            if self.quick_key(key, command, window, cx) {
                cx.stop_propagation();
                cx.notify();
            }
            return;
        }
        let option = event.keystroke.modifiers.alt;
        if command && option && self.diff.tab == diffview::Tab::Files {
            match key {
                "f" => self.next_unviewed(),
                "t" => self.next_unresolved(),
                _ => return,
            }
            cx.stop_propagation();
            cx.notify();
            return;
        }
        // ⌘↩ sends what is being written on lines of a diff.
        if command && key == "enter" && self.diff.range.is_some() && self.sheet.is_none() {
            self.keep_comment(window, cx);
            cx.stop_propagation();
            cx.notify();
            return;
        }
        if command && key == "enter" && self.sheet.is_none() {
            let writing = self
                .fields
                .comment
                .read(cx)
                .focus_handle(cx)
                .is_focused(window);
            if let (true, Some(item)) = (writing, self.shown_detail().map(|d| d.item.clone())) {
                self.post_comment(item, window, cx);
                cx.stop_propagation();
                return;
            }
        }
        let handled = match key {
            "escape" => {
                if self.menu.take().is_none()
                    && self.sheet.take().is_none()
                    && !std::mem::take(&mut self.settings_open)
                {
                    if self.expanded {
                        self.expanded = false;
                    } else {
                        set_text(&self.fields.search, "", window, cx);
                        self.focus.focus(window, cx);
                    }
                }
                true
            }
            "1" | "2" | "3" | "4" | "5" if command && self.signed_in => {
                let at = key.parse::<usize>().unwrap_or(1) - 1;
                self.show_area(nav::SECTIONS[at].0, cx);
                true
            }
            "f" if command && self.signed_in => {
                self.fields.search.update(cx, |f, cx| f.focus(window, cx));
                true
            }
            "up" | "down"
                if self.signed_in && self.sheet.is_none() && self.focus.is_focused(window) =>
            {
                self.step_list(if key == "up" { -1 } else { 1 }, cx);
                true
            }
            _ => false,
        };
        if handled {
            cx.stop_propagation();
            cx.notify();
        }
    }

    fn banners(&mut self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let t = th();
        let mut banners = Vec::new();
        let limit = self.client.as_ref().and_then(|c| {
            c.rate_status().limit(
                &[crate::rate::Resource::Core, crate::rate::Resource::Graphql],
                chrono::Utc::now(),
            )
        });
        let messages = [
            limit.map(|l| (l.message(), false)),
            self.banner.clone().map(|b| (b, true)),
        ];
        for (index, (message, closable)) in messages.into_iter().flatten().enumerate() {
            let close = closable.then(|| {
                self.button(
                    ("close-banner", index),
                    Btn::square("close", "Dismiss"),
                    cx,
                    |this, _, _| this.banner = None,
                )
            });
            banners.push(
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(8.))
                    .mx(px(12.))
                    .mt(px(10.))
                    .px(px(12.))
                    .py(px(6.))
                    .rounded(px(10.))
                    .bg(rgba(if closable { t.red } else { t.amber } << 8 | 0x1c))
                    .child(icon("warning", 14., if closable { t.red } else { t.amber }))
                    .child(div().flex_1().min_w_0().child(message))
                    .children(close)
                    .into_any_element(),
            );
        }
        banners
    }

    /// The bar, the repository list where it belongs, and what the chosen page holds.
    fn shell(&mut self, window: &mut Window, cx: &mut Context<Self>) -> Div {
        let width = window.viewport_size().width;
        let narrow = width < px(1180.);
        let banners = self.banners(cx);
        let expanded = self.expanded && matches!(self.location.top(), Some(Route::Item(_)));
        let body = self.page_body(expanded, window, cx);
        let listed = !expanded && self.location.selection.area() == Area::Repos;
        let repos = listed.then(|| self.repo_list(narrow, cx));
        let filters = (!expanded).then(|| self.filter_bar(cx)).flatten();
        div()
            .flex()
            .flex_col()
            .size_full()
            .child(self.top_bar(narrow, cx))
            .child(
                div().flex().flex_1().min_h_0().children(repos).child(
                    div()
                        .flex()
                        .flex_col()
                        .flex_1()
                        .min_w_0()
                        .min_h_0()
                        .children(banners)
                        .children(filters)
                        .child(
                            div()
                                .flex()
                                .flex_1()
                                .min_h_0()
                                .gap(px(12.))
                                .p(px(12.))
                                .child(body.0)
                                .children(body.1),
                        ),
                ),
            )
    }
}

impl Render for Main {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let t = th();
        if std::mem::take(&mut self.search_reset) {
            set_text(&self.fields.search, "", window, cx);
        }
        if self.signed_in && !self.fields.token.read(cx).value().is_empty() {
            set_text(&self.fields.token, "", window, cx);
        }
        self.follow_item(window, cx);
        self.land(cx);
        let body = if self.signed_in {
            self.shell(window, cx)
        } else {
            self.sign_in_page(cx)
        };
        // A search of the settings does not outlast them.
        if !self.settings_open && !self.fields.filter_settings.read(cx).value().is_empty() {
            set_text(&self.fields.filter_settings, "", window, cx);
            self.focus.focus(window, cx);
        }
        let settings = self.settings_open.then(|| self.settings_window(window, cx));
        let sheet = self.sheet_window(window, cx);
        let quick = self.quick_window(window, cx);
        div()
            .id("window")
            .track_focus(&self.focus)
            .capture_key_down(cx.listener(Self::key))
            .on_action(cx.listener(|this, _: &QuickOpen, window, cx| {
                if this.signed_in {
                    this.open_quick(window, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &Refresh, _, cx| this.reload(cx)))
            .on_action(cx.listener(|this, _: &Back, _, cx| this.go_back(cx)))
            .on_action(cx.listener(|this, _: &Forward, _, cx| this.go_forward(cx)))
            .on_action(cx.listener(|this, _: &NewPullRequest, window, cx| {
                if this.signed_in {
                    this.open_new_pull_request(None, window, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &NewIssue, window, cx| {
                if this.signed_in {
                    // In the repository being looked at, or that of what is picked.
                    let repo = match (&this.location.selection, this.location.top()) {
                        (_, Some(Route::Item(item))) => Some(item.repo.clone()),
                        (Selection::Repo(name), _) => Some(name.clone()),
                        _ => None,
                    };
                    match repo.filter(|r| !r.is_empty()) {
                        Some(repo) => this.open_new_issue(repo, window, cx),
                        None => this.toast("Open a repository first.", cx),
                    }
                    cx.notify();
                }
            }))
            .on_action(cx.listener(|this, _: &OpenSettings, _, cx| {
                this.settings_open = true;
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &CheckForUpdates, _, cx| {
                this.settings_open = true;
                this.settings_tab = 2;
                this.check_for_updates(true, cx);
            }))
            .relative()
            .size_full()
            .bg(rgb(t.page))
            .text_color(rgb(t.text))
            .font_family("Inter")
            .text_size(px(13.))
            .child(body)
            .children(settings)
            .children(sheet)
            .children(quick)
            .when_some(self.toast.clone(), |d, toast| {
                d.child(
                    div()
                        .absolute()
                        .bottom(px(18.))
                        .left_0()
                        .w_full()
                        .flex()
                        .justify_center()
                        .child(
                            div()
                                .px(px(16.))
                                .py(px(9.))
                                .rounded(px(10.))
                                .bg(rgb(t.card))
                                .border_1()
                                .border_color(rgba(t.line_2))
                                .shadow_lg()
                                .child(toast),
                        ),
                )
            })
    }
}

/// The icons, built into the program.
struct Icons;

macro_rules! icons {
    ($($name:literal),* $(,)?) => {
        fn icon_bytes(path: &str) -> Option<&'static [u8]> {
            match path {
                $(concat!("icons/", $name, ".svg") => {
                    Some(include_bytes!(concat!("../../assets/icons/", $name, ".svg")))
                })*
                _ => None,
            }
        }
    };
}

icons!(
    "board", "bolt", "check", "chevron", "clock", "close", "comment", "commit", "copy", "down",
    "download", "expand", "eye", "file", "folder", "gear", "github", "globe", "home", "inbox",
    "issue", "key", "left", "list", "more", "open", "play", "plus", "power", "pr", "repo",
    "restart", "right", "search", "spinner", "stop", "tag", "trash", "up", "user", "warning",
);

impl AssetSource for Icons {
    fn load(&self, path: &str) -> gpui_kit::Result<Option<Cow<'static, [u8]>>> {
        // The components ask for their own icons, such as a text field's clear button.
        match icon_bytes(path) {
            Some(bytes) => Ok(Some(Cow::Borrowed(bytes))),
            None => gpui_kit::assets::Assets.load(path),
        }
    }

    fn list(&self, _: &str) -> gpui_kit::Result<Vec<SharedString>> {
        Ok(Vec::new())
    }
}

fn menus() -> Vec<Menu> {
    let menu = |name: &'static str, items: Vec<MenuItem>| Menu {
        name: name.into(),
        items,
        disabled: false,
    };
    use gpui_kit::component::input::{Copy, Cut, Paste, Redo, SelectAll, Undo};
    vec![
        menu(
            "PRimeRust",
            vec![
                MenuItem::action("Check for Updates…", CheckForUpdates),
                MenuItem::action("Settings…", OpenSettings),
                MenuItem::separator(),
                MenuItem::action("Quit PRimeRust", Quit),
            ],
        ),
        menu(
            "File",
            vec![
                MenuItem::action("New Pull Request", NewPullRequest),
                MenuItem::action("New Issue", NewIssue),
            ],
        ),
        menu(
            "Edit",
            vec![
                MenuItem::os_action("Undo", Undo, OsAction::Undo),
                MenuItem::os_action("Redo", Redo, OsAction::Redo),
                MenuItem::separator(),
                MenuItem::os_action("Cut", Cut, OsAction::Cut),
                MenuItem::os_action("Copy", Copy, OsAction::Copy),
                MenuItem::os_action("Paste", Paste, OsAction::Paste),
                MenuItem::os_action("Select All", SelectAll, OsAction::SelectAll),
            ],
        ),
        menu(
            "View",
            vec![
                MenuItem::action("Quick Open…", QuickOpen),
                MenuItem::action("Refresh", Refresh),
                MenuItem::separator(),
                MenuItem::action("Back", Back),
                MenuItem::action("Forward", Forward),
            ],
        ),
        menu(
            "Window",
            vec![
                MenuItem::action("Minimize", Minimize),
                MenuItem::action("Close", CloseWindow),
            ],
        ),
    ]
}

/// Opens the window and stays until the app is quit. Closing the window only hides it, so that the
/// menu bar item and notifications carry on.
pub fn run() {
    gpui_kit::application().with_assets(Icons).run(move |cx| {
        gpui_kit::init(cx);
        if let Err(error) = cx
            .text_system()
            .add_fonts(FONTS.iter().map(|f| Cow::Borrowed(*f)).collect())
        {
            eprintln!("cannot load the fonts: {error}");
        }
        cx.bind_keys([
            KeyBinding::new("cmd-q", Quit, None),
            KeyBinding::new("cmd-m", Minimize, None),
            KeyBinding::new("cmd-w", CloseWindow, None),
            KeyBinding::new("cmd-k", QuickOpen, None),
            KeyBinding::new("cmd-p", QuickOpen, None),
            KeyBinding::new("cmd-n", NewIssue, None),
            KeyBinding::new("cmd-r", Refresh, None),
            KeyBinding::new("cmd-[", Back, None),
            KeyBinding::new("cmd-]", Forward, None),
            KeyBinding::new("cmd-shift-n", NewPullRequest, None),
            KeyBinding::new("cmd-,", OpenSettings, None),
        ]);
        crate::mac::start_notifications();
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(Bounds::centered(
                None,
                size(px(1360.), px(860.)),
                cx,
            ))),
            window_min_size: Some(size(px(1000.), px(600.))),
            titlebar: Some(TitlebarOptions {
                title: Some("PRimeRust".into()),
                appears_transparent: true,
                traffic_light_position: Some(point(px(16.), px(17.))),
            }),
            ..Default::default()
        };
        cx.on_action(|_: &Quit, cx| cx.quit());
        gpui_kit::open_window(options, cx, move |window, cx| {
            let main = cx.new(|cx| Main::new(window, cx));
            theme::follow(main.read(cx).settings.appearance, window, cx);
            // To look at the menu bar panel without a pointer on the menu bar.
            if std::env::args().any(|a| a == "--panel") {
                crate::mac::press(crate::mac::Press::Panel(2000., 40.));
            }
            window.on_window_should_close(cx, |_, cx| {
                cx.hide();
                false
            });
            let handle = window.window_handle();
            cx.on_action(move |_: &Minimize, cx| {
                let _ = handle.update(cx, |_, window, _| window.minimize_window());
            });
            cx.on_action(|_: &CloseWindow, cx| cx.hide());
            main
        })
        .detach_and_log_err(cx);
        cx.set_menus(menus());
        cx.activate(true);
    });
}
