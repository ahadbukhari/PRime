//! The sign-in page.

use super::controls::*;
use super::theme::th;
use crate::app::Main;
use gpui_kit::component::input::Input;
use gpui_kit::*;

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
                Btn::new("Sign in with GitHub.com")
                    .icon("github")
                    .primary()
                    .busy(connecting),
                cx,
                |this, _, cx| {
 if !this.fields.server.read(cx).value().trim().is_empty(){this.sign_in.message=Some("For Enterprise, use the token field below. Clear the hostname to use browser sign-in.".into());return}
 this.browser_sign_in(cx)
 },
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
                |this, _, cx| {
                    if let Ok(host) = crate::github::server(&this.fields.server.read(cx).value()) {
                        cx.open_url(&NEW_TOKEN.replace(
                            "github.com",
                            if host.is_empty() { "github.com" } else { &host },
                        ))
                    }
                },
            );
            body = body
                .child(browser)
                .child(faint("or use a classic personal access token over HTTPS"))
                .child(Input::new(&self.fields.server))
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
}
