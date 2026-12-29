//! What the newer pages read: kept as GitHub's JSON, asked for when first drawn.

use super::Main;
use crate::github::{Client, Error};
use gpui_kit::*;
use serde_json::Value;

impl Main {
    /// What is known under `key`, reading it if nothing is, or if something was changed since.
    pub fn want(
        &mut self,
        key: &str,
        cx: &mut Context<Self>,
        read: impl FnOnce(&Client) -> Result<Value, Error> + Send + 'static,
    ) -> (Option<Value>, Option<String>) {
        let stale = self.store.stale.contains(key);
        let entry = self.store.data.entry(key.to_string()).or_default();
        let untried = entry.value.is_none() && entry.error.is_none();
        if !entry.loading && (untried || stale) {
            self.store.stale.remove(key);
            if self.demo {
                entry.finish(Ok(crate::demo::data(key)));
            } else if self.client.is_some() {
                entry.loading = true;
                let key = key.to_string();
                self.fetch(cx, read, move |this, result, _| {
                    this.store.data.entry(key).or_default().finish(result)
                });
            }
        }
        let entry = &self.store.data[key];
        (entry.value.clone(), entry.error.clone())
    }

    /// Everything read this way is read again the next time it is drawn.
    pub fn forget(&mut self) {
        self.store.stale = self.store.data.keys().cloned().collect();
    }

    /// Makes a change, then reads what is on show again.
    pub fn act(
        &mut self,
        cx: &mut Context<Self>,
        done: &str,
        work: impl FnOnce(&Client) -> Result<(), Error> + Send + 'static,
    ) {
        self.write(cx, done, work, |this, cx| this.reload(cx));
    }
}

impl Main {
    pub fn save_personal(&mut self) {
        if let Some(owner) = &self.owner {
            if crate::persist::save_personal(owner, &self.store.personal).is_err() {
                self.banner = Some("Unable to save local drafts and preferences.".into());
            }
        }
    }
    pub fn save_note(&mut self, key: String, title: String, body: String) {
        let notes = &mut self.store.personal.notes;
        if title.is_empty() && body.is_empty() {
            if notes.remove(&key).is_none() {
                return;
            }
        } else {
            let value = (title, body);
            if notes.get(&key) == Some(&value) {
                return;
            }
            notes.insert(key, value);
        }
        self.save_personal()
    }
    pub fn wake_notes(&mut self, cx: &mut Context<Self>) {
        let now = chrono::Utc::now();
        let ready: Vec<_> = self
            .store
            .personal
            .snoozed
            .values()
            .filter(|(until, _)| *until <= now)
            .map(|(_, n)| n.clone())
            .collect();
        if ready.is_empty() {
            return;
        }
        for note in ready {
            self.store.personal.snoozed.remove(&note.id);
            if self.settings.notifications {
                if let Some(url) = note.web_url() {
                    self.announce("Reminder", &note.reference(), &note.title, &url);
                }
            }
            self.banner = Some(format!("Reminder · {} · {}", note.repo, note.title));
            if !self.store.inbox.items.iter().any(|n| n.id == note.id) {
                self.store.inbox.items.insert(0, note);
            }
        }
        self.save_personal();
        cx.notify()
    }
}
