//! Running Actions: approving deployments, and a repository's secrets, variables and caches.

use super::controls::*;
use super::form::*;
use crate::app::Main;
use crate::github::{api_error, Client, Error, Request};
use crate::model::*;
use gpui_kit::*;
use serde_json::{json, Value};

/// Names go into the address, so only what GitHub allows in one.
fn name_is_valid(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with(|c: char| c.is_ascii_digit())
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
}

/// GitHub takes a secret only sealed with the repository's public key.
fn put_secret(c: &Client, repo: &str, name: &str, value: &str) -> Result<(), Error> {
    let key = c.get(format!("/repos/{repo}/actions/secrets/public-key"))?;
    let unreadable = || api_error("GitHub’s key for this repository can’t be read.");
    let bytes: [u8; 32] = unbase64(&s(&key["key"]))
        .and_then(|b| b.try_into().ok())
        .ok_or_else(unreadable)?;
    let sealed = crypto_box::PublicKey::from(bytes)
        .seal(&mut crypto_box::aead::OsRng, value.as_bytes())
        .map_err(|_| api_error("The secret couldn’t be encrypted."))?;
    let body = json!({ "encrypted_value": base64(&sealed), "key_id": key["key_id"] });
    let path = format!("/repos/{repo}/actions/secrets/{name}");
    c.send(Request::new("PUT", path).body(body)).map(drop)
}

impl Main {
    /// Deployments a run is waiting for someone to approve.
    pub(super) fn pending_deployments(&mut self, run: &Run, cx: &mut Context<Self>) -> Option<Div> {
        if !run.state().active() {
            return None;
        }
        let path = format!(
            "/repos/{}/actions/runs/{}/pending_deployments",
            run.repo(),
            run.id
        );
        let asked = path.clone();
        let (found, _) = self.want(&format!("pending:{}", run.id), cx, move |c| c.get(asked));
        let waiting = rows(&found?);
        if waiting.is_empty() {
            return None;
        }
        let mut card = panel().child(heading("Waiting for approval", Vec::new()));
        for (index, pending) in waiting.iter().enumerate() {
            let id = pending["environment"]["id"].clone();
            let name = s(&pending["environment"]["name"]);
            let mut buttons = Vec::new();
            if pending["current_user_can_approve"] == true {
                for (at, (state, text, done)) in [
                    ("approved", "Approve and deploy", "Approved."),
                    ("rejected", "Reject", "Rejected."),
                ]
                .into_iter()
                .enumerate()
                {
                    let (path, id) = (path.clone(), id.clone());
                    buttons.push(self.sure(
                        ("deployment", index * 2 + at),
                        text,
                        format!("{text}: {name}?"),
                        done,
                        cx,
                        move |c| {
                            let body =
                                json!({ "environment_ids": [id], "state": state, "comment": "" });
                            c.send(Request::new("POST", path.clone()).body(body))
                                .map(drop)
                        },
                    ));
                }
            }
            card = card.child(entry(name, String::new(), buttons));
        }
        Some(card)
    }

    /// The Actions tab's secrets, variables or caches.
    pub(super) fn actions_admin(
        &mut self,
        repo: &str,
        section: u8,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let (kind, key, title) = match section {
            1 => ("secrets", "secrets", "Secrets"),
            2 => ("variables", "variables", "Variables"),
            _ => ("caches", "actions_caches", "Caches"),
        };
        let path = format!("/repos/{repo}/actions/{kind}?per_page=100");
        let (found, error) = self.want(&format!("{kind}:{repo}"), cx, move |c| c.get(path));
        let items = found.as_ref().map(|f| rows(&f[key]));
        let mut actions = Vec::new();
        if section != 3 {
            let repo = repo.to_string();
            actions.push(self.small("admin-new", "New", cx, move |this, window, cx| {
                this.edit_setting(repo.clone(), section, None, window, cx)
            }));
        }
        let mut card = panel().child(heading(title, actions));
        card = card.children(standing(
            &items.clone().map(Value::Array),
            &error,
            "There are none.",
        ));
        for (index, item) in items.unwrap_or_default().into_iter().enumerate() {
            let name = s(&item["name"]);
            let (label, under) = match section {
                1 => (
                    name.clone(),
                    format!("updated {}", when(&item["updated_at"])),
                ),
                2 => (name.clone(), s(&item["value"])),
                _ => (
                    s(&item["key"]),
                    format!(
                        "{} · {:.1} MB · used {}",
                        s(&item["ref"]),
                        item["size_in_bytes"].as_f64().unwrap_or(0.) / 1_048_576.,
                        when(&item["last_accessed_at"])
                    ),
                ),
            };
            let mut buttons = Vec::new();
            if section != 3 {
                let (repo, name) = (repo.to_string(), name.clone());
                let value = (section == 2).then(|| s(&item["value"]));
                buttons.push(self.small(
                    ("admin-edit", index),
                    "Change",
                    cx,
                    move |this, window, cx| {
                        let now = Some((name.clone(), value.clone().unwrap_or_default()));
                        this.edit_setting(repo.clone(), section, now, window, cx)
                    },
                ));
            }
            let id = if section == 3 {
                s(&item["id"])
            } else {
                name.clone()
            };
            let path = format!("/repos/{repo}/actions/{kind}/{id}");
            buttons.push(self.sure(
                ("admin-delete", index),
                "Delete",
                format!("Delete {label}?"),
                "Deleted.",
                cx,
                move |c| c.send(Request::new("DELETE", path.clone())).map(drop),
            ));
            card = card.child(entry(label, under, buttons));
        }
        card.into_any_element()
    }

    /// A new secret or variable, or a new value for one there is.
    fn edit_setting(
        &mut self,
        repo: String,
        section: u8,
        now: Option<(String, String)>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let existing = now.as_ref().map(|n| n.0.clone());
        let secret = section == 1;
        let mut asks = Vec::new();
        if existing.is_none() {
            asks.push(Ask::Line("NAME", String::new()));
        }
        // Keys run over several lines, which a one-line box would join up.
        asks.push(Ask::Area("VALUE", now.map(|n| n.1).unwrap_or_default()));
        let title = match &existing {
            Some(name) => format!("Change {name}"),
            None if secret => "New secret".into(),
            None => "New variable".into(),
        };
        self.ask(
            title,
            "Save",
            "",
            asks,
            window,
            cx,
            move |this, answers, cx| {
                let repo = repo.clone();
                let new = existing.is_none();
                let name = existing.clone().unwrap_or_else(|| answers[0].clone());
                let value = answers.last().cloned().unwrap_or_default();
                if !name_is_valid(&name) {
                    return this.sheet_failed(
                    "A name is letters, numbers and underscores, and doesn’t start with a number.",
                );
                }
                if value.is_empty() {
                    return this.sheet_failed("Type a value.");
                }
                this.act(cx, "Saved.", move |c| {
                    if secret {
                        return put_secret(c, &repo, &name, &value);
                    }
                    let body = json!({ "name": name, "value": value });
                    let base = format!("/repos/{repo}/actions/variables");
                    let request = if new {
                        Request::new("POST", base)
                    } else {
                        Request::new("PATCH", format!("{base}/{name}"))
                    };
                    c.send(request.body(body)).map(drop)
                });
            },
        );
    }
}
