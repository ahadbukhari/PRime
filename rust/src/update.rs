//! Updates from GitHub releases: checked, downloaded, verified and put in place of this app.

use crate::app::Main;
use gpui_kit::*;
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;

const LATEST: &str = "https://api.github.com/repos/ahadbukhari/PRimeRust/releases/latest";
/// The release workflow names the version after the tag; other builds use the crate's.
pub const VERSION: &str = match option_env!("PRIME_VERSION") {
    Some(version) => version,
    None => env!("CARGO_PKG_VERSION"),
};

/// The commit count of this copy, which tells apart releases of the same version.
pub const BUILD: Option<&str> = option_env!("PRIME_BUILD");

#[derive(Clone, Debug, PartialEq)]
pub struct Update {
    pub version: String,
    download: String,
    sha256: String,
    pub page: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum State {
    Idle,
    Checking,
    UpToDate,
    Available(Update),
    Downloading(u64),
    Installing,
    Failed(String),
}

impl State {
    pub fn busy(&self) -> bool {
        matches!(
            self,
            Self::Checking | Self::Downloading(_) | Self::Installing
        )
    }

    pub fn label(&self) -> String {
        match self {
            Self::Idle => String::new(),
            Self::Checking => "Checking…".into(),
            Self::UpToDate => "PRimeRust is up to date.".into(),
            Self::Available(u) => format!("PRimeRust {} is available.", u.version),
            Self::Downloading(bytes) => format!("Downloading… {:.1} MB", *bytes as f64 / 1e6),
            Self::Installing => "Installing…".into(),
            Self::Failed(message) => message.clone(),
        }
    }
}

/// Whether the release tagged `tag` is later than version `number`, build `build`.
/// Builds only break a tie when both sides name one.
fn newer(tag: &str, number: &str, build: Option<&str>) -> bool {
    let theirs = tag.split_once('-').and_then(|t| t.1.parse::<u64>().ok());
    let ours = build.and_then(|b| b.parse::<u64>().ok());
    match version(tag).cmp(&version(number)) {
        std::cmp::Ordering::Equal => matches!((theirs, ours), (Some(t), Some(o)) if t > o),
        order => order.is_gt(),
    }
}

/// `v1.2.3` or `v1.2.3-45` as numbers that compare.
fn version(tag: &str) -> Option<[u64; 3]> {
    let number = tag.strip_prefix('v').unwrap_or(tag).split('-').next()?;
    let parts: Vec<u64> = number
        .split('.')
        .map(|p| p.parse().ok())
        .collect::<Option<_>>()?;
    parts.try_into().ok()
}

fn latest() -> Result<Option<Update>, String> {
    let agent = crate::github::agent();
    let mut response = agent
        .get(LATEST)
        .header("Accept", "application/vnd.github+json")
        .call()
        .map_err(|e| e.to_string())?;
    match response.status().as_u16() {
        200 => {}
        404 => return Ok(None),
        403 | 429 => {
            return Err("GitHub is limiting requests from this network. Try again later.".into())
        }
        status => return Err(format!("GitHub answered with status {status}.")),
    }
    let body = response
        .body_mut()
        .read_to_vec()
        .map_err(|e| e.to_string())?;
    let v: serde_json::Value = serde_json::from_slice(&body).map_err(|e| e.to_string())?;
    let tag = v["tag_name"].as_str().unwrap_or("");
    if version(tag).is_none() {
        return Err(format!("The latest release has an unexpected tag, {tag}."));
    };
    if !newer(tag, VERSION, BUILD) {
        return Ok(None);
    }
    let Some(image) = v["assets"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|a| a["name"].as_str().is_some_and(|n| n.ends_with(".dmg")))
    else {
        return Ok(None);
    };
    let Some(sha256) = image["digest"]
        .as_str()
        .and_then(|d| d.strip_prefix("sha256:"))
    else {
        return Err("GitHub gave no checksum for the download, so it cannot be verified.".into());
    };
    Ok(Some(Update {
        version: tag.trim_start_matches('v').into(),
        download: image["browser_download_url"].as_str().unwrap_or("").into(),
        sha256: sha256.to_lowercase(),
        page: v["html_url"].as_str().unwrap_or("").into(),
    }))
}

fn run(tool: &str, arguments: &[&std::ffi::OsStr]) -> Result<String, String> {
    let output = Command::new(tool)
        .args(arguments)
        .output()
        .map_err(|e| e.to_string())?;
    if !output.status.success() {
        return Err(format!(
            "{} failed while installing the update.",
            tool.rsplit('/').next().unwrap_or(tool)
        ));
    }
    Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
}

/// The bundle this program runs from.
fn bundle() -> Option<PathBuf> {
    let program = std::env::current_exe().ok()?;
    let app = program.parent()?.parent()?.parent()?;
    app.extension()
        .is_some_and(|e| e == "app")
        .then(|| app.to_path_buf())
}

fn download(url: &str, target: &Path, received: &AtomicU64) -> Result<String, String> {
    if !url.starts_with("https://") {
        return Err("The download has an unexpected address.".into());
    }
    let mut response = crate::github::agent()
        .get(url)
        .call()
        .map_err(|e| e.to_string())?;
    if response.status().as_u16() != 200 {
        return Err(format!(
            "The download failed with status {}.",
            response.status().as_u16()
        ));
    }
    let mut reader = response.body_mut().with_config().limit(u64::MAX).reader();
    let mut file = std::fs::File::create(target).map_err(|e| e.to_string())?;
    let mut hash = Sha256::new();
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let read = reader.read(&mut buffer).map_err(|e| e.to_string())?;
        if read == 0 {
            return Ok(hash.finalize().iter().map(|b| format!("{b:02x}")).collect());
        }
        hash.update(&buffer[..read]);
        file.write_all(&buffer[..read]).map_err(|e| e.to_string())?;
        received.fetch_add(read as u64, Ordering::Relaxed);
    }
}

fn install(update: &Update, app: &Path, received: &AtomicU64) -> Result<(), String> {
    let path = app.to_string_lossy();
    if path.starts_with("/Volumes/") || path.contains("/AppTranslocation/") {
        return Err(
            "PRimeRust cannot replace itself here. Move it to your Applications folder and try again."
                .into(),
        );
    }
    let work = app
        .parent()
        .ok_or("No folder")?
        .join(format!(".PRimeRust-update-{}", std::process::id()));
    std::fs::create_dir(&work).map_err(|_| {
        "PRimeRust cannot replace itself here. Move it to your Applications folder and try again."
    })?;
    let result = install_from(update, app, &work, received);
    let _ = std::fs::remove_dir_all(&work);
    result
}

fn install_from(
    update: &Update,
    app: &Path,
    work: &Path,
    received: &AtomicU64,
) -> Result<(), String> {
    let image = work.join("update.dmg");
    if download(&update.download, &image, received)? != update.sha256 {
        return Err("The download does not match its published checksum.".into());
    }
    let mount = work.join("image");
    std::fs::create_dir(&mount).map_err(|e| e.to_string())?;
    let flags = ["-nobrowse", "-readonly", "-noautoopen", "-mountpoint"];
    let mut arguments: Vec<&std::ffi::OsStr> = vec!["attach".as_ref(), image.as_os_str()];
    arguments.extend(flags.iter().map(std::ffi::OsStr::new));
    arguments.push(mount.as_os_str());
    run("/usr/bin/hdiutil", &arguments)?;
    let staged = work.join("PRimeRust.app");
    let copied = run(
        "/usr/bin/ditto",
        &[mount.join("PRimeRust.app").as_os_str(), staged.as_os_str()],
    );
    let _ = run(
        "/usr/bin/hdiutil",
        &["detach".as_ref(), mount.as_os_str(), "-force".as_ref()],
    );
    copied?;
    run(
        "/usr/bin/codesign",
        &[
            "--verify".as_ref(),
            "--deep".as_ref(),
            "--strict".as_ref(),
            staged.as_os_str(),
        ],
    )?;
    let info = |key: &str| {
        let command = format!("Print :{key}");
        let plist = staged.join("Contents/Info.plist");
        run(
            "/usr/libexec/PlistBuddy",
            &["-c".as_ref(), command.as_ref(), plist.as_os_str()],
        )
    };
    let (number, build) = match update.version.split_once('-') {
        Some((number, build)) => (number, Some(build)),
        None => (update.version.as_str(), None),
    };
    if info("CFBundleIdentifier")? != crate::BUNDLE_ID
        || info("CFBundleShortVersionString")? != number
        || build.is_some_and(|b| info("CFBundleVersion").ok().as_deref() != Some(b))
    {
        return Err("The downloaded app is not the release it claims to be.".into());
    }
    let old = work.join("old.app");
    std::fs::rename(app, &old).map_err(|e| e.to_string())?;
    std::fs::rename(&staged, app).map_err(|e| {
        let _ = std::fs::rename(&old, app);
        e.to_string()
    })
}

fn relaunch(app: &Path) {
    let script =
        r#"while /bin/kill -0 "$0" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open "$1""#;
    let _ = Command::new("/bin/sh")
        .arg("-c")
        .arg(script)
        .arg(std::process::id().to_string())
        .arg(app)
        .spawn();
}

impl Main {
    pub fn start_update_checks(&mut self, cx: &mut Context<Self>) {
        if cfg!(debug_assertions) {
            return;
        }
        cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_secs(5)).await;
            loop {
                let asked = this.update(cx, |this, cx| {
                    if this.settings.automatic_updates {
                        this.check_for_updates(false, cx);
                    }
                });
                if asked.is_err() {
                    break;
                }
                cx.background_executor()
                    .timer(Duration::from_secs(6 * 60 * 60))
                    .await;
            }
        })
        .detach();
    }

    /// `asked` is a check from the menu, which always answers with an alert.
    pub fn check_for_updates(&mut self, asked: bool, cx: &mut Context<Self>) {
        if self.updater.busy() {
            return;
        }
        self.updater = State::Checking;
        cx.notify();
        cx.spawn(async move |this, cx| {
            let found = cx.background_executor().spawn(async { latest() }).await;
            let _ = this.update(cx, |this, cx| {
                this.updater = match found {
                    Ok(Some(update)) => State::Available(update),
                    Ok(None) => State::UpToDate,
                    Err(message) => State::Failed(message),
                };
                match &this.updater {
                    // A scheduled check offers each version once.
                    State::Available(u) if asked || this.offered != u.version => {
                        this.offered = u.version.clone();
                        this.offer_update(u.clone(), cx);
                    }
                    State::UpToDate if asked => this.alert(
                        "PRimeRust is up to date",
                        format!("You have version {VERSION}."),
                        cx,
                    ),
                    State::Failed(message) if asked => {
                        this.alert("Could not check for updates", message.clone(), cx)
                    }
                    _ => {}
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn alert(&self, title: &'static str, message: String, cx: &mut Context<Self>) {
        let window = self.window;
        cx.defer(move |cx| {
            let _ = window.update(cx, |_, window, cx| {
                drop(window.prompt(PromptLevel::Info, title, Some(&message), &["OK"], cx));
            });
        });
    }

    fn offer_update(&self, update: Update, cx: &mut Context<Self>) {
        let window = self.window;
        cx.spawn(async move |this, cx| {
            let title = format!("PRimeRust {} is available", update.version);
            let message =
                format!("You have version {VERSION}. PRimeRust will relaunch after installing.");
            let choice = window.update(cx, |_, window, cx| {
                cx.activate(true);
                window.activate_window();
                window.prompt(
                    PromptLevel::Info,
                    &title,
                    Some(&message),
                    &["Install and Relaunch", "Later", "Release Notes"],
                    cx,
                )
            });
            let Ok(choice) = choice else { return };
            match choice.await {
                Ok(0) => {
                    let _ = this.update(cx, |this, cx| this.install_update(cx));
                }
                Ok(2) => {
                    cx.update(|cx| cx.open_url(&update.page));
                }
                _ => {}
            }
        })
        .detach();
    }

    pub fn install_update(&mut self, cx: &mut Context<Self>) {
        let State::Available(update) = self.updater.clone() else {
            return;
        };
        let Some(app) = bundle() else {
            self.updater =
                State::Failed("This is a development build, so it will not be replaced.".into());
            return;
        };
        self.updater = State::Downloading(0);
        let received = Arc::new(AtomicU64::new(0));
        let counting = received.clone();
        cx.spawn(async move |this, cx| {
            let installing = {
                let app = app.clone();
                cx.background_executor()
                    .spawn(async move { install(&update, &app, &counting) })
            };
            let watch = this.clone();
            let progress = cx.spawn(async move |cx| loop {
                cx.background_executor()
                    .timer(Duration::from_millis(300))
                    .await;
                let shown = watch.update(cx, |this, cx| {
                    this.updater = State::Downloading(received.load(Ordering::Relaxed));
                    cx.notify();
                });
                if shown.is_err() {
                    break;
                }
            });
            let result = installing.await;
            drop(progress);
            let _ = this.update(cx, |this, cx| {
                match result {
                    Ok(()) => {
                        this.updater = State::Installing;
                        relaunch(&app);
                        cx.quit();
                    }
                    Err(message) => {
                        this.alert("The update was not installed", message.clone(), cx);
                        this.updater = State::Failed(message);
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }
}

#[cfg(test)]
mod tests {
    use super::{newer, version};

    #[test]
    fn versions_compare_by_number() {
        assert!(version("v1.10.0") > version("v1.9.9-20"));
        assert_eq!(version("nonsense"), None);
        assert!(newer("v1.2.3-45", "1.2.3", Some("44")));
        assert!(!newer("v1.2.3", "1.2.3", Some("44")));
        assert!(newer("v1.3.0", "1.2.3", None));
    }
}
