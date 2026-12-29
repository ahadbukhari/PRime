//! Signing in through the browser with GitHub's device flow.

use super::{api_error, Credential, Error, Result};
use chrono::Utc;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const CLIENT_ID: &str = "Ov23li3KAnD1KXbgUnkX";
const SCOPES: &str = "repo read:org project offline_access";

#[derive(Clone, Debug)]
pub struct Code {
    pub user_code: String,
    pub url: String,
    device_code: String,
    interval: u64,
    expires: crate::model::Date,
}

fn post(agent: &ureq::Agent, address: &str, fields: Value) -> Result<Value> {
    let mut response = agent
        .post(address)
        .header("Accept", "application/json")
        .header("Content-Type", "application/json")
        .send(fields.to_string())
        .map_err(|e| Error::Network(e.to_string()))?;
    let status = response.status().as_u16();
    let body = response.body_mut().read_to_vec().unwrap_or_default();
    serde_json::from_slice(&body)
        .map_err(|_| api_error(format!("GitHub answered the sign-in with status {status}.")))
}

fn failure(answer: &Value) -> Error {
    api_error(match answer["error"].as_str() {
        Some("expired_token") => "The code ran out before it was approved. Start again.",
        Some("access_denied") => "The sign-in was cancelled on GitHub.",
        Some("device_flow_disabled") => "Browser sign-in is turned off for this app on GitHub.",
        _ => answer["error_description"]
            .as_str()
            .unwrap_or("GitHub couldn't sign you in."),
    })
}

fn credential(answer: &Value, session: Option<String>) -> Option<Credential> {
    let token = answer["access_token"].as_str().filter(|t| !t.is_empty())?;
    match answer["refresh_token"].as_str().filter(|t| !t.is_empty()) {
        Some(refresh) => Some(Credential {
            host: String::new(),
            access_token: token.into(),
            refresh_token: Some(refresh.into()),
            expires: answer["expires_in"]
                .as_i64()
                .map(|s| Utc::now() + chrono::Duration::seconds(s)),
            session,
        }),
        None => Some(Credential::token(token)),
    }
}

pub fn request_code() -> Result<Code> {
    let answer = post(
        &super::agent(),
        "https://github.com/login/device/code",
        json!({ "client_id": CLIENT_ID, "scope": SCOPES }),
    )?;
    let (Some(device), Some(user), Some(url)) = (
        answer["device_code"].as_str(),
        answer["user_code"].as_str(),
        answer["verification_uri"].as_str(),
    ) else {
        return Err(failure(&answer));
    };
    if !url.starts_with("https://github.com/") {
        return Err(api_error(
            "GitHub gave an unexpected address to sign in at.",
        ));
    }
    Ok(Code {
        user_code: user.into(),
        url: url.into(),
        device_code: device.into(),
        interval: answer["interval"].as_u64().unwrap_or(5),
        expires: Utc::now()
            + chrono::Duration::seconds(answer["expires_in"].as_i64().unwrap_or(900)),
    })
}

/// Waits until the code is approved. `None` once `cancelled` is set.
pub fn wait_for_token(code: &Code, cancelled: &AtomicBool) -> Result<Option<Credential>> {
    let agent = super::agent();
    let mut interval = code.interval;
    let session = format!(
        "device-{}-{}",
        Utc::now().timestamp_micros(),
        std::process::id()
    );
    // Answers GitHub doesn't document are taken to be passing, a few times over.
    let mut strange = 0;
    while code.expires > Utc::now() {
        for _ in 0..interval * 10 {
            if cancelled.load(Ordering::Relaxed) {
                return Ok(None);
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        let answer = match post(
            &agent,
            "https://github.com/login/oauth/access_token",
            json!({ "client_id": CLIENT_ID, "device_code": code.device_code,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code" }),
        ) {
            Err(Error::Network(_)) => continue,
            other => other?,
        };
        if let Some(found) = credential(&answer, Some(session.clone())) {
            return Ok(Some(found));
        }
        match answer["error"].as_str() {
            Some("authorization_pending") => strange = 0,
            Some("slow_down") => interval = answer["interval"].as_u64().unwrap_or(interval + 5),
            Some("expired_token" | "access_denied" | "device_flow_disabled") => {
                return Err(failure(&answer))
            }
            other => {
                strange += 1;
                if strange >= 3 {
                    return Err(api_error(format!(
                        "GitHub didn’t give a token: {} ({})",
                        failure(&answer),
                        other.unwrap_or("no error code")
                    )));
                }
            }
        }
    }
    Err(failure(&json!({ "error": "expired_token" })))
}

pub(super) fn renew(
    agent: &ureq::Agent,
    refresh: &str,
    session: Option<String>,
) -> Result<Credential> {
    let answer = post(
        agent,
        "https://github.com/login/oauth/access_token",
        json!({ "client_id": CLIENT_ID, "grant_type": "refresh_token", "refresh_token": refresh }),
    )?;
    if let Some(found) = credential(&answer, session) {
        return Ok(found);
    }
    if answer["error"] == "bad_refresh_token" {
        return Err(Error::Unauthorized);
    }
    Err(failure(&answer))
}
