//! The sign-in page and the settings.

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
const NEW_TOKEN: &str = "https://github.com/settings/tokens/new?scopes=repo,workflow,read:org,project,notifications&description=PRimeRust";

impl Main {
    pub(super) fn sign_in_page(&mut self, cx: &mut Context<Self>) -> Div {
        let t = th();
        let frame = div()
            .flex()
            .flex_col()
            .size_full()
            .items_center()
            .justify_center()
            .gap(px(12.));
        if self.starting {
            return frame.child(spinner(t.text_3));
        }
        let mut body = card()
            .w(px(440.))
            .p(px(24.))
            .gap(px(12.))
            .justify_center()
            .items_center()
            .child(
                div()
                    .font_family("Inter Display")
                    .text_size(px(20.))
                    .child("Connect to GitHub"),
            );
        if let Some(message) = &self.sign_in.message {
            body = body.child(problem(message).w_full());
        }
        if let Some(code) = self.sign_in.code.clone() {
            let (user_code, url) = (code.user_code.clone(), code.url.clone());
            let copy = self.button(
                "copy-code",
                Btn::new("Copy code").icon("copy"),
                cx,
                move |this, _, cx| {
                    cx.write_to_clipboard(ClipboardItem::new_string(user_code.clone()));
                    this.toast("Code copied.", cx);
                },
            );
            let open = self.button(
                "open-code",
                Btn::new("Open GitHub").primary(),
                cx,
                move |_, _, cx| cx.open_url(&url),
            );
            let cancel = self.button("cancel-code", Btn::new("Cancel"), cx, |this, _, _| {
                this.cancel_sign_in()
            });
            body = body
                .child(muted("Enter this code on GitHub to connect:"))
                .child(
                    div()
                        .font_family("Menlo")
                        .text_size(px(28.))
                        .child(code.user_code),
                )
                .child(
                    div()
                        .flex()
                        .gap(px(8.))
                        .child(cancel)
                        .child(copy)
                        .child(open),
                );
        } else {
            let connecting = self.sign_in.connecting;
            let browser = self.button(
                "browser-sign-in",
                Btn::new("Sign in with GitHub")
                    .icon("github")
                    .primary()
                    .busy(connecting),
                cx,
                |this, _, cx| this.browser_sign_in(cx),
            );
            let token = self.button(
                "token-sign-in",
                Btn::new("Connect").enabled(!connecting),
                cx,
                |this, _, cx| {
                    let token = this.fields.token.read(cx).value().to_string();
                    this.connect_token(&token, cx);
                },
            );
            let new_token = self.button(
                "new-token",
                Btn::new("Create a token").icon("open"),
                cx,
                |_, _, cx| cx.open_url(NEW_TOKEN),
            );
            body = body
                .child(browser)
                .child(faint("or use a classic personal access token"))
                .child(
                    div()
                        .flex()
                        .w_full()
                        .gap(px(8.))
                        .child(
                            div()
                                .flex_1()
                                .child(Input::new(&self.fields.token).mask_toggle()),
                        )
                        .child(token),
                )
                .child(new_token);
        }
        let remember = self.remember;
        let stay = self.button(
            "stay",
            if remember {
                Btn::new("Stay signed in on this Mac")
                    .icon("check")
                    .on(true)
            } else {
                Btn::new("Stay signed in on this Mac")
            },
            cx,
            |this, _, _| this.set_remember(!this.remember),
        );
        let stay = if remember { stay } else { stay.opacity(0.8) };
        body = body.child(stay);
        if self.sign_in.can_retry {
            body = body.child(self.button(
                "retry",
                Btn::new("Try again").icon("restart"),
                cx,
                |this, _, cx| match this.sign_in.unchecked.take() {
                    Some(credential) => this.connect(credential, false, cx),
                    None => this.restore_connection(cx),
                },
            ));
        }
        frame.child(
            div()
                .flex()
                .items_stretch()
                .gap(px(12.))
                .child(Self::introduction())
                .child(body),
        )
    }

    /// What the app is for, beside the ways to sign in. Dark in both appearances, like the icon.
    fn introduction() -> Div {
        let feature = |image: &str, color: u32, text: &'static str| {
            div()
                .flex()
                .items_center()
                .gap(px(10.))
                .child(icon(image, 15., color))
                .child(text)
        };
        div()
            .flex()
            .flex_col()
            .justify_center()
            .w(px(320.))
            .p(px(30.))
            .gap(px(14.))
            .rounded(px(14.))
            .bg(rgb(0x1c1e33))
            .text_color(rgb(0xffffff))
            .child(icon("github", 40., 0xffffff))
            .child(
                div()
                    .font_family("Inter Display")
                    .text_size(px(22.))
                    .child("Welcome to PRimeRust"),
            )
            .child(
                div()
                    .text_color(rgb(0xb9bbc9))
                    .child("GitHub, in one Mac app."),
            )
            .child(feature("pr", 0x4ade80, "Review and merge pull requests"))
            .child(feature("inbox", 0xf87171, "Keep up with your inbox"))
            .child(feature("play", 0xfb923c, "Watch workflow runs"))
            .child(feature("board", 0xf472b6, "Plan with project boards"))
    }

    fn setting(name: &str, control: impl IntoElement) -> Div {
        div()
            .flex()
            .items_center()
            .gap(px(12.))
            .child(div().flex_1().child(name.to_string()))
            .child(control)
    }

    pub(super) fn settings_window(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let t = th();
        let settings = self.settings.clone();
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
        let on_off = |on: bool| if on { "On" } else { "Off" };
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
            Btn::new("Check now").busy(self.updater.busy()),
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
        let sign_out = (self.signed_in).then(|| {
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
        let close = self.button(
            "close-settings",
            Btn::new("Done").primary(),
            cx,
            |this, _, _| this.settings_open = false,
        );
        let status = self.updater.label();
        let shown = self.settings_tab;
        let tabs = self.segments(
            "settings-tab",
            &[(0u8, "General"), (1, "Account"), (2, "Updates")],
            shown,
            cx,
            |this, tab, _, _| this.settings_tab = tab,
        );
        let page = div().flex().flex_col().gap(px(12.)).min_h(px(190.));
        let page = match shown {
            0 => page
                .child(Self::setting("Refresh every", interval))
                .child(Self::setting("Appearance", appearance))
                .child(Self::setting("Notifications", notifications))
                .child(Self::setting("Open at login", login))
                .child(faint(crate::mac::login_note())),
            1 => {
                let account = self.store.viewer.as_ref().map_or_else(
                    || "Not signed in".to_string(),
                    |v| format!("Signed in as {}", v.login),
                );
                page.child(muted(account))
                    .child(Self::setting("Stay signed in", stay))
                    .children(sign_out.map(|b| div().flex().child(b)))
            }
            _ => page
                .child(Self::setting("Check for updates automatically", automatic))
                .child(Self::setting(
                    &format!("Version {}", update::VERSION),
                    div()
                        .flex()
                        .gap(px(8.))
                        .child(check)
                        .children(notes)
                        .children(install),
                ))
                .when(!status.is_empty(), |d| d.child(faint(status))),
        };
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
                    .w(px(520.))
                    .p(px(20.))
                    .gap(px(12.))
                    .shadow_lg()
                    .child(title("Settings"))
                    .child(div().flex().child(tabs))
                    .child(page)
                    .child(div().h(px(1.)).bg(rgba(t.line)))
                    .child(div().flex().child(div().flex_1()).child(close)),
            )
            .into_any_element()
    }
}
