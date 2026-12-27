//! PRime: GitHub pull requests, reviews, Actions and releases in one window.

/// Its own, so that it sits beside the Swift app.
pub const BUNDLE_ID: &str = "io.github.ahadbukhari.PRimeRust";
/// The Swift app's, whose settings are taken over on the first run.
pub const SWIFT_BUNDLE_ID: &str = "io.github.ahadbukhari.PRime";

mod app;
mod demo;
mod diff;
mod dispatch;
mod github;
mod mac;
mod model;
mod persist;
mod queries;
mod quick;
mod rate;
mod syntax;
mod ui;
mod update;

/// A person's picture, without the token: the address is public and redirects to another host.
pub fn github_picture(url: &str) -> Option<gpui_kit::Image> {
    let mut answer = github::agent()
        .get(url)
        .header("User-Agent", "PRimeRust")
        .call()
        .ok()?;
    if !answer.status().is_success() {
        return None;
    }
    let bytes = answer
        .body_mut()
        .with_config()
        .limit(2_000_000)
        .read_to_vec()
        .ok()?;
    let format = match bytes.get(..4)? {
        [0x89, b'P', b'N', b'G'] => gpui_kit::ImageFormat::Png,
        [0xff, 0xd8, ..] => gpui_kit::ImageFormat::Jpeg,
        [b'G', b'I', b'F', _] => gpui_kit::ImageFormat::Gif,
        _ => return None,
    };
    Some(gpui_kit::Image::from_bytes(format, bytes))
}

fn main() {
    ui::run()
}
