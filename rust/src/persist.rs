//! What is kept on this Mac: settings, pending review comments, the remembered sign-in and the
//! last lists. Every file is readable by its owner only.

use crate::app::state::Location;
use crate::github::Credential;
use crate::model::*;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::PathBuf;

pub fn home() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| "/".into())
}

fn support() -> PathBuf {
    home()
        .join("Library/Application Support")
        .join(crate::BUNDLE_ID)
}

fn caches() -> PathBuf {
    home().join("Library/Caches").join(crate::BUNDLE_ID)
}

fn read<T: DeserializeOwned>(path: PathBuf) -> Option<T> {
    serde_json::from_slice(&std::fs::read(path).ok()?).ok()
}

/// Writes beside the file and moves it over, so that a crash can't leave half of it.
fn write<T: Serialize>(path: PathBuf, value: &T) -> std::io::Result<()> {
    let folder = path.parent().ok_or(std::io::ErrorKind::InvalidInput)?;
    std::fs::create_dir_all(folder)?;
    std::fs::set_permissions(folder, std::fs::Permissions::from_mode(0o700))?;
    let partial = path.with_extension("part");
    let _ = std::fs::remove_file(&partial);
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&partial)?;
    file.write_all(&serde_json::to_vec(value)?)?;
    std::fs::rename(partial, path)
}

#[derive(Clone, Copy, Default, PartialEq, Debug, Serialize, Deserialize)]
pub enum Appearance {
    #[default]
    System,
    Light,
    Dark,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub refresh_seconds: u64,
    pub notifications: bool,
    pub automatic_updates: bool,
    pub appearance: Appearance,
    pub split_diff: bool,
    pub hide_whitespace: bool,
    pub group_by_repo: bool,
    /// Full names of the repositories pinned to the top of the sidebar.
    pub pinned: Vec<String>,
    /// Sidebar sections that are folded, or for those that start folded, opened.
    pub folded: Vec<String>,
    /// What a conversation shows: everything, comments or activity.
    pub conversation_filter: u8,
    pub merge_method: MergeMethod,
    pub unread_only: bool,
    /// The file tree beside a diff is put away.
    pub hide_tree: bool,
    /// How the lists of pull requests and repositories are sorted.
    pub list_sort: u8,
    pub repo_sort: u8,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            refresh_seconds: 120,
            notifications: true,
            automatic_updates: true,
            appearance: Appearance::System,
            split_diff: false,
            hide_whitespace: false,
            group_by_repo: true,
            pinned: Vec::new(),
            folded: Vec::new(),
            conversation_filter: 0,
            merge_method: MergeMethod::Merge,
            unread_only: true,
            hide_tree: false,
            list_sort: 0,
            repo_sort: 0,
        }
    }
}

pub fn settings() -> Settings {
    let path = support().join("settings.json");
    if path.exists() {
        read(path).unwrap_or_default()
    } else {
        earlier::settings()
    }
}

pub fn save_settings(settings: &Settings) {
    let _ = write(support().join("settings.json"), settings);
}

pub fn drafts() -> HashMap<String, ReviewDraft> {
    let path = support().join("review-drafts.json");
    if path.exists() {
        return read(path).unwrap_or_default();
    }
    let drafts = earlier::drafts();
    if !drafts.is_empty() {
        save_drafts(&drafts);
    }
    drafts
}

pub fn save_drafts(drafts: &HashMap<String, ReviewDraft>) {
    let _ = write(support().join("review-drafts.json"), drafts);
}

pub fn forget_drafts() {
    // An empty file, so that what the Swift app kept isn't read in again.
    save_drafts(&HashMap::new());
}

/// The remembered sign-in, in the form the Swift app uses.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    #[serde(default)]
    host: String,
    access_token: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    refresh_token: Option<String>,
    /// Seconds since the start of 2001.
    #[serde(skip_serializing_if = "Option::is_none")]
    expires: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    session: Option<String>,
}

const YEAR_2001: i64 = 978_307_200;

impl From<&Credential> for Session {
    fn from(c: &Credential) -> Self {
        Self {
            host: c.host.clone(),
            access_token: c.access_token.clone(),
            refresh_token: c.refresh_token.clone(),
            expires: c.expires.map(|e| (e.timestamp() - YEAR_2001) as f64),
            session: c.session.clone(),
        }
    }
}

impl From<Session> for Credential {
    fn from(s: Session) -> Self {
        Self {
            host: s.host.clone(),
            access_token: s.access_token,
            refresh_token: s.refresh_token,
            expires: s
                .expires
                .and_then(|e| chrono::DateTime::from_timestamp(e as i64 + YEAR_2001, 0)),
            session: s.session,
        }
    }
}

fn session_file() -> PathBuf {
    support().join("Connection/github-session.json")
}

/// Only a file that nobody else can read is trusted.
pub fn connection() -> Option<Credential> {
    let path = session_file();
    let mode = std::fs::symlink_metadata(&path).ok()?.permissions().mode();
    if mode & 0o077 != 0 {
        return None;
    }
    read::<Session>(path).map(Into::into)
}

pub fn save_connection(credential: &Credential) -> std::io::Result<()> {
    write(session_file(), &Session::from(credential))
}

pub fn forget_connection() {
    let _ = std::fs::remove_file(session_file());
}

/// What the Swift app keeps in its preferences. It is only read.
mod earlier {
    use super::{Appearance, Settings};
    use crate::model::*;
    use objc2::rc::Retained;
    use objc2::AnyThread;
    use objc2_foundation::{NSString, NSUserDefaults};
    use serde::Deserialize;
    use std::collections::HashMap;

    fn swift() -> Retained<NSUserDefaults> {
        let name = NSString::from_str(crate::SWIFT_BUNDLE_ID);
        NSUserDefaults::initWithSuiteName(NSUserDefaults::alloc(), Some(&name))
            .unwrap_or_else(NSUserDefaults::standardUserDefaults)
    }

    fn text(key: &str) -> Option<String> {
        swift()
            .stringForKey(&NSString::from_str(key))
            .map(|s| s.to_string())
    }

    fn flag(key: &str, otherwise: bool) -> bool {
        let defaults = swift();
        let key = NSString::from_str(key);
        if defaults.objectForKey(&key).is_none() {
            return otherwise;
        }
        defaults.boolForKey(&key)
    }

    pub fn settings() -> Settings {
        let plain = Settings::default();
        let seconds = swift().integerForKey(&NSString::from_str("refreshInterval"));
        Settings {
            refresh_seconds: if seconds > 0 {
                seconds as u64
            } else {
                plain.refresh_seconds
            },
            notifications: flag("notificationsEnabled", true),
            automatic_updates: flag("automaticUpdateChecks", true),
            appearance: match text("appearance").as_deref() {
                Some("Light") => Appearance::Light,
                Some("Dark") => Appearance::Dark,
                _ => Appearance::System,
            },
            split_diff: text("diffStyle").as_deref() == Some("Side by Side"),
            hide_whitespace: flag("diffIgnoresWhitespace", false),
            group_by_repo: flag("groupByRepo", true),
            pinned: text("pinnedRepositories")
                .map(|t| t.lines().map(str::to_string).collect())
                .unwrap_or_default(),
            conversation_filter: match text("conversationFilter").as_deref() {
                Some("Comments") => 1,
                Some("Activity") => 2,
                _ => 0,
            },
            merge_method: match text("mergeMethod").as_deref() {
                Some("squash") => MergeMethod::Squash,
                Some("rebase") => MergeMethod::Rebase,
                _ => MergeMethod::Merge,
            },
            unread_only: flag("notificationsUnreadOnly", true),
            ..plain
        }
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Range {
        path: String,
        side: String,
        line: i64,
        start_side: Option<String>,
        start_line: Option<i64>,
    }

    #[derive(Deserialize)]
    struct Comment {
        range: Range,
        body: String,
    }

    #[derive(Deserialize)]
    struct Draft {
        commit: Option<String>,
        comments: Vec<Comment>,
    }

    fn side(name: &str) -> Side {
        if name == "LEFT" {
            Side::Left
        } else {
            Side::Right
        }
    }

    pub fn read_drafts(data: &[u8]) -> HashMap<String, ReviewDraft> {
        let Ok(kept) = serde_json::from_slice::<HashMap<String, Draft>>(data) else {
            return HashMap::new();
        };
        kept.into_iter()
            .map(|(id, draft)| {
                let comments = draft
                    .comments
                    .into_iter()
                    .map(|c| DraftComment {
                        range: LineRange {
                            path: c.range.path,
                            side: side(&c.range.side),
                            line: c.range.line,
                            start_side: c.range.start_side.as_deref().map(side),
                            start_line: c.range.start_line,
                        },
                        body: c.body,
                    })
                    .collect();
                let commit = draft.commit;
                (id, ReviewDraft { commit, comments })
            })
            .collect()
    }

    pub fn drafts() -> HashMap<String, ReviewDraft> {
        swift()
            .dataForKey(&NSString::from_str("reviewDrafts"))
            .map(|d| read_drafts(&d.to_vec()))
            .unwrap_or_default()
    }
}

/// Names whose data a cache file holds, without holding the token.
pub fn owner(cache_key: &str) -> String {
    Sha256::digest(cache_key.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Snapshot {
    pub owner: String,
    pub viewer: Option<Viewer>,
    pub pulls: Vec<(PrFilter, ItemPages)>,
    pub issues: ItemPages,
    pub repos: Vec<Repo>,
    pub projects: Vec<Project>,
    pub runs: Vec<Run>,
    pub inbox: Vec<Notification>,
}

pub fn snapshot(owner: &str) -> Option<Snapshot> {
    read::<Snapshot>(caches().join("snapshot.json")).filter(|s| s.owner == owner)
}

pub fn save_snapshot(snapshot: &Snapshot) {
    let _ = write(caches().join("snapshot.json"), snapshot);
}

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Workspace {
    pub owner: String,
    pub location: Location,
    pub branches: HashMap<String, String>,
}

pub fn workspace(owner: &str) -> Option<Workspace> {
    read::<Workspace>(support().join("workspace.json")).filter(|w| w.owner == owner)
}

pub fn save_workspace(workspace: &Workspace) {
    let _ = write(support().join("workspace.json"), workspace);
}

pub fn clear_workspace() {
    let _ = std::fs::remove_file(support().join("workspace.json"));
}

pub fn clear_caches() {
    let _ = std::fs::remove_file(caches().join("snapshot.json"));
    clear_workspace();
}

#[cfg(test)]
mod tests {
    use super::{earlier, Session};
    use crate::github::Credential;
    use crate::model::Side;

    #[test]
    fn reads_what_the_swift_app_kept() {
        let session: Session = serde_json::from_str(
            r#"{"accessToken":"a","refreshToken":"r","expires":800000000.5,"session":"s"}"#,
        )
        .unwrap();
        let credential = Credential::from(session);
        assert_eq!(credential.expires.unwrap().timestamp(), 1_778_307_200);
        assert_eq!(Session::from(&credential).expires, Some(800_000_000.0));

        let drafts = earlier::read_drafts(
            br#"{"PR_1":{"commit":"abc","comments":[{"id":"x","body":"b",
                "range":{"path":"a.rs","side":"LEFT","line":3}}]}}"#,
        );
        assert_eq!(drafts["PR_1"].comments[0].range.side, Side::Left);
    }
}

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Personal {
    pub searches: std::collections::BTreeMap<String, String>,
    pub notes: HashMap<String, (String, String)>,
    pub snoozed: HashMap<String, (Date, Notification)>,
    pub model: String,
}
pub fn personal(owner: &str) -> Personal {
    read(support().join(format!("local-{owner}.json"))).unwrap_or_default()
}
pub fn save_personal(owner: &str, data: &Personal) -> std::io::Result<()> {
    write(support().join(format!("local-{owner}.json")), data)
}

#[cfg(test)]
mod local_tests {
    use super::Personal;
    #[test]
    fn local_state_round_trip() {
        let mut state = Personal::default();
        state
            .notes
            .insert("issue:a/b".into(), ("title".into(), "body".into()));
        state
            .notes
            .insert("pull:a/b".into(), ("draft".into(), "body2".into()));
        state
            .searches
            .insert("Waiting".into(), "review-requested:@me".into());
        let restored: Personal =
            serde_json::from_slice(&serde_json::to_vec(&state).unwrap()).unwrap();
        assert_eq!(restored.notes, state.notes);
        assert_eq!(restored.searches, state.searches);
    }
}
