//! The app's one view: its state, and what it does.

mod data;
mod load;
mod session;
pub mod state;

use crate::github::{signin, ActivityPoll, Client};
use crate::model::*;
use crate::persist::{self, Settings};
use crate::ui::{DiffPane, Fields, QuickPanel, Sheet};
use gpui_kit::*;
use state::{Area, Location, Picture, Selection, Store};
use std::collections::{HashMap, HashSet};
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

/// The sign-in page's state.
#[derive(Default)]
pub struct SignIn {
    pub connecting: bool,
    pub message: Option<String>,
    pub can_retry: bool,
    /// A new sign-in that GitHub has yet to answer for.
    pub unchecked: Option<crate::github::Credential>,
    pub code: Option<signin::Code>,
    pub cancel: Option<Arc<AtomicBool>>,
}

/// Tells a new notification from the ones that were already there.
#[derive(Default)]
pub struct ActivityWatch {
    pub last_modified: Option<String>,
    newest: Option<Date>,
    baseline: bool,
}

impl ActivityWatch {
    pub fn observe(&mut self, poll: &ActivityPoll) -> bool {
        if poll.last_modified.is_some() {
            self.last_modified.clone_from(&poll.last_modified);
        }
        if !poll.modified {
            return false;
        }
        let new = self.baseline && poll.newest > self.newest;
        self.newest = self.newest.max(poll.newest);
        self.baseline = true;
        new
    }
}

pub struct Main {
    pub client: Option<Arc<Client>>,
    /// Goes up on sign-in and sign-out, so that late answers to an old session are dropped.
    pub generation: u64,
    pub owner: Option<String>,
    pub signed_in: bool,
    pub starting: bool,
    pub demo: bool,
    pub remember: bool,
    pub keep_renewed: Arc<AtomicBool>,
    pub sign_in: SignIn,
    pub store: Store,
    pub settings: Settings,
    pub drafts: HashMap<String, ReviewDraft>,

    pub location: Location,
    pub back: Vec<Location>,
    pub forward: Vec<Location>,
    pub last_area: Vec<(Area, Selection)>,
    /// The start page has given way to a repository, or didn't need to.
    pub landed: bool,
    pub code_search: Option<(String, String)>,
    pub blame: bool,
    pub planning_open: bool,
    pub refs_section: u8,
    /// Repository, base and head of the comparison on show.
    pub compared: Option<(String, String, String)>,
    pub actions_section: u8,
    pub security_section: u8,

    pub refreshing: bool,
    pub refreshed_at: Option<Date>,
    pub activity: ActivityWatch,
    pub writing: bool,
    pub banner: Option<String>,
    pub toast: Option<String>,
    pub toast_count: u64,

    pub fields: Fields,
    /// The list's search field is to be emptied at the next picture.
    pub search_reset: bool,
    pub menu: Option<&'static str>,
    /// The comment whose reaction picker is open.
    pub menu_key: Option<String>,
    /// Threads folded the other way from how they start: open, or shut once resolved.
    pub open_threads: HashSet<String>,
    /// Items whose checks were folded or unfolded by hand.
    pub toggled_checks: HashSet<String>,
    pub sheet: Option<Sheet>,
    /// Goes up with every dialog, so that late answers find the right one.
    pub sheet_serial: u64,
    /// The project page shows its Overview instead of its board.
    pub project_overview: bool,
    pub runs_failed_only: bool,
    /// The repositories page shows only this account's.
    pub repo_owner: Option<String>,
    /// General, Account, Updates or About.
    pub settings_tab: u8,
    pub settings_scroll: ScrollHandle,
    /// The project card whose "Move to" list is open.
    pub moving_card: Option<String>,
    pub runs_workflow: Option<i64>,
    /// A Markdown file is shown as written rather than rendered.
    pub source_shown: bool,
    pub quick: Option<QuickPanel>,
    pub search_budget: crate::quick::Budget,
    pub diff: DiffPane,
    pub collapsed: HashSet<String>,
    /// By repository, and whether it is the Issues tab.
    pub repo_lists: HashMap<(String, bool), state::ListChoice>,
    /// The diff has the whole window.
    pub expanded: bool,
    pub settings_open: bool,
    pub pictures: HashMap<String, Picture>,
    pub updater: crate::update::State,
    /// The newest version an alert has already offered.
    pub offered: String,
    pub window: AnyWindowHandle,
    pub focus: FocusHandle,
}

impl Main {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let focus = cx.focus_handle();
        focus.focus(window, cx);
        let mut main = Self {
            client: None,
            generation: 0,
            owner: None,
            signed_in: false,
            starting: true,
            demo: false,
            remember: false,
            keep_renewed: Default::default(),
            sign_in: SignIn::default(),
            store: Store::default(),
            settings: persist::settings(),
            drafts: persist::drafts(),
            location: Location::default(),
            back: Vec::new(),
            forward: Vec::new(),
            last_area: Vec::new(),
            landed: false,
            code_search: None,
            blame: false,
            planning_open: false,
            refs_section: 0,
            compared: None,
            actions_section: 0,
            security_section: 0,
            refreshing: false,
            refreshed_at: None,
            activity: ActivityWatch::default(),
            writing: false,
            banner: None,
            toast: None,
            toast_count: 0,
            fields: Fields::new(window, cx),
            search_reset: false,
            menu: None,
            menu_key: None,
            open_threads: HashSet::new(),
            toggled_checks: HashSet::new(),
            sheet: None,
            sheet_serial: 0,
            project_overview: false,
            runs_failed_only: false,
            repo_owner: None,
            moving_card: None,
            settings_tab: 0,
            settings_scroll: ScrollHandle::new(),
            runs_workflow: None,
            source_shown: false,
            quick: None,
            search_budget: Default::default(),
            diff: DiffPane::default(),
            collapsed: HashSet::new(),
            repo_lists: HashMap::new(),
            expanded: false,
            settings_open: false,
            pictures: HashMap::new(),
            updater: crate::update::State::Idle,
            offered: String::new(),
            window: window.window_handle(),
            focus,
        };
        main.subscribe(window, cx);
        main.store.inbox.unread_only = main.settings.unread_only;
        if std::env::args().any(|a| a == "--demo") {
            crate::demo::load(&mut main);
        } else {
            main.restore_connection(cx);
        }
        main.start_update_checks(cx);
        main
    }

    pub fn save_settings(&self) {
        if !self.demo {
            persist::save_settings(&self.settings);
        }
    }

    pub fn save_drafts(&self) {
        if !self.demo {
            persist::save_drafts(&self.drafts);
        }
    }
}
