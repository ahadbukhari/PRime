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
