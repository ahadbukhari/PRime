//! GitHub's GraphQL and REST APIs. Every call blocks, so the app makes them off the main thread.

mod api;
mod cli;
mod conversation;
mod everyday;
mod parse;
pub mod signin;

pub use api::{ActivityPoll, SearchResults};
pub use parse::picture_url;

use crate::rate::{self, Limit, Resource, Tracker};
use chrono::Utc;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::Read;
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[derive(Debug, Clone)]
pub enum Error {
    Unauthorized,
    MissingScope(String),
    Api(String),
    RateLimited(Limit),
    /// GitHub couldn't be reached.
    Network(String),
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        match self {
            Self::Unauthorized => f.write_str("Invalid or expired GitHub token."),
            Self::MissingScope(m) => write!(f, "Your token is missing a permission. {m}"),
            Self::Api(m) => f.write_str(m),
            Self::RateLimited(limit) => f.write_str(&limit.message()),
            Self::Network(m) => write!(f, "GitHub couldn't be reached. {m}"),
        }
    }
}

pub type Result<T> = std::result::Result<T, Error>;

pub fn api_error(message: impl Into<String>) -> Error {
    Error::Api(message.into())
}

#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Credential {
    pub host: String,
    pub access_token: String,
    pub refresh_token: Option<String>,
    pub expires: Option<crate::model::Date>,
    /// Stays the same while a browser sign-in's tokens are renewed.
    pub session: Option<String>,
}

impl Credential {
    pub fn token(token: impl Into<String>) -> Self {
        Self {
            access_token: token.into(),
            ..Self::default()
        }
    }

    fn due(&self) -> bool {
        self.refresh_token.is_some()
            && self
                .expires
                .is_some_and(|e| e - Utc::now() < chrono::Duration::minutes(5))
    }

    pub fn cache_key(&self) -> &str {
        self.session.as_deref().unwrap_or(&self.access_token)
    }
}

pub fn server(input: &str) -> Result<String> {
    let input = input.trim();
    if input.is_empty() {
        return Ok(String::new());
    }
    let host = input
        .strip_prefix("https://")
        .unwrap_or(input)
        .trim_end_matches('/')
        .to_ascii_lowercase();
    if host == "github.com" {
        return Ok(String::new());
    }
    if host.len() > 253
        || !host.contains('.')
        || host.split('.').any(|part| {
            part.is_empty()
                || part.len() > 63
                || part.starts_with('-')
                || part.ends_with('-')
                || !part.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
    {
        return Err(api_error(
            "Enter the Enterprise hostname only, for example git.example.org.",
        ));
    }
    Ok(host)
}

fn api_url(host: &str, path: &str, upload: bool) -> Result<String> {
    let host = server(host)?;
    let base = if host.is_empty() {
        if upload {
            "https://uploads.github.com".into()
        } else {
            "https://api.github.com".into()
        }
    } else if upload {
        format!("https://{host}/api/uploads")
    } else if path == "/graphql" {
        format!("https://{host}/api")
    } else {
        format!("https://{host}/api/v3")
    };
    Ok(format!("{base}{path}"))
}

// Only for constructing web links. Authenticated requests always use their own credential.
static WEB: std::sync::RwLock<String> = std::sync::RwLock::new(String::new());
pub fn set_server(host: &str) {
    *WEB.write().unwrap() = host.into();
}
pub fn web_host() -> String {
    let host = WEB.read().unwrap();
    if host.is_empty() {
        "github.com".into()
    } else {
        host.clone()
    }
}

#[test]
fn enterprise_routes() {
    assert_eq!(
        api_url("git.example.org", "/graphql", false).unwrap(),
        "https://git.example.org/api/graphql"
    );
    assert_eq!(
        api_url("git.example.org", "/user", false).unwrap(),
        "https://git.example.org/api/v3/user"
    );
    assert_eq!(
        api_url("", "/user", false).unwrap(),
        "https://api.github.com/user"
    );
    for bad in [
        "a.b@other.tld",
        "http://git.example.org",
        "host.tld/path",
        "x.y?z",
        "x.y#z",
        "x.y:123",
    ] {
        assert!(server(bad).is_err());
    }
}

struct Raw {
    status: u16,
    headers: ureq::http::HeaderMap,
    body: Vec<u8>,
}

impl Raw {
    fn header(&self, name: &str) -> Option<&str> {
        self.headers.get(name)?.to_str().ok()
    }
}

/// The request as it is before it is signed.
pub(crate) struct Request {
    method: &'static str,
    path: String,
    accept: &'static str,
    body: Option<Value>,
    extra: Option<(&'static str, String)>,
    /// A file to send as it is, to the upload host.
    upload: Option<Vec<u8>>,
}

impl Request {
    pub(crate) fn new(method: &'static str, path: impl Into<String>) -> Self {
        Self {
            method,
            path: path.into(),
            accept: "application/vnd.github+json",
            body: None,
            extra: None,
            upload: None,
        }
    }

    pub(crate) fn body(mut self, body: Value) -> Self {
        self.body = Some(body);
        self
    }

    pub(crate) fn accept(mut self, accept: &'static str) -> Self {
        self.accept = accept;
        self
    }

    /// Sends `file` to `uploads.github.com` in place of a JSON body.
    pub(crate) fn upload(mut self, file: Vec<u8>) -> Self {
        self.upload = Some(file);
        self
    }

    pub(crate) fn raw(mut self) -> Self {
        self.accept = "application/vnd.github.raw+json";
        self
    }

    pub(crate) fn header(mut self, name: &'static str, value: String) -> Self {
        self.extra = Some((name, value));
        self
    }
}

#[derive(Default)]
struct State {
    cli: cli::Supplement,
    credential: Credential,
    tracker: Tracker,
    renewed: Option<Arc<dyn Fn(Credential) + Send + Sync>>,
}

pub struct Client {
    agent: ureq::Agent,
    state: Mutex<State>,
    /// Held while a token is renewed: a refresh token works only once.
    renewing: Mutex<()>,
}

pub(crate) fn agent() -> ureq::Agent {
    ureq::Agent::config_builder()
        .http_status_as_error(false)
        .timeout_global(Some(Duration::from_secs(60)))
        .user_agent("PRimeRust")
        .build()
        .into()
}

impl Client {
    pub fn new(credential: Credential) -> Self {
        Self {
            agent: agent(),
            state: Mutex::new(State {
                credential,
                ..State::default()
            }),
            renewing: Mutex::new(()),
        }
    }

    pub fn on_renewed(&self, renewed: impl Fn(Credential) + Send + Sync + 'static) {
        self.state.lock().unwrap().renewed = Some(Arc::new(renewed));
    }

    pub fn credential(&self) -> Credential {
        self.state.lock().unwrap().credential.clone()
    }

    pub fn rate_status(&self) -> rate::Status {
        self.state.lock().unwrap().tracker.status()
    }

    fn renew(&self, stale: &str) -> Result<()> {
        let _one = self.renewing.lock().unwrap();
        let credential = self.credential();
        // Renewed while this request was waiting.
        if credential.access_token != stale {
            return Ok(());
        }
        let Some(refresh) = credential.refresh_token.clone() else {
            return Ok(());
        };
        match signin::renew(&self.agent, &refresh, credential.session.clone()) {
            Ok(renewed) => {
                let callback = {
                    let mut state = self.state.lock().unwrap();
                    state.credential = renewed.clone();
                    state.renewed.clone()
                };
                if let Some(callback) = callback {
                    callback(renewed);
                }
                Ok(())
            }
            Err(Error::Unauthorized) => {
                self.state.lock().unwrap().credential.refresh_token = None;
                Err(Error::Unauthorized)
            }
            Err(other) => Err(other),
        }
    }

    fn perform(&self, request: &Request, token: &str) -> Result<ureq::http::Response<ureq::Body>> {
        let url = api_url(
            &self.credential().host,
            &request.path,
            request.upload.is_some(),
        )?;
        let kind = if request.upload.is_some() {
            "application/octet-stream"
        } else {
            "application/json"
        };
        let mut builder = ureq::http::Request::builder()
            .method(request.method)
            .uri(url)
            .header("Accept", request.accept)
            .header("Content-Type", kind)
            .header("Authorization", format!("Bearer {token}"));
        if let Some((name, value)) = &request.extra {
            builder = builder.header(*name, value);
        }
        let body = match (&request.upload, &request.body) {
            (Some(file), _) => file.clone(),
            (None, Some(body)) => body.to_string().into_bytes(),
            (None, None) => Vec::new(),
        };
        let built = builder.body(body).map_err(|e| api_error(e.to_string()))?;
        let built = self
            .agent
            .configure_request(built)
            .allow_non_standard_methods(true);
        // A release file can take far longer to send than an answer takes to read.
        let built = if request.upload.is_some() {
            built.timeout_global(Some(Duration::from_secs(1800)))
        } else {
            built
        }
        .build();
        self.agent
            .run(built)
            .map_err(|e| Error::Network(e.to_string()))
    }

    /// Sends once, and once more with a renewed token if the first was refused.
    fn respond(&self, request: &Request) -> Result<ureq::http::Response<ureq::Body>> {
        let resource = Resource::of_path(&request.path);
        if let Some(limit) = self.rate_status().limit(&[resource], Utc::now()) {
            return Err(Error::RateLimited(limit));
        }
        let mut credential = self.credential();
        if credential.access_token.is_empty() {
            return Err(Error::Unauthorized);
        }
        if credential.due() {
            self.renew(&credential.access_token)?;
            credential = self.credential();
        }
        let response = self.perform(request, &credential.access_token)?;
        if response.status() == 401 && credential.refresh_token.is_some() {
            self.renew(&credential.access_token)?;
            return self.perform(request, &self.credential().access_token);
        }
        Ok(response)
    }

    fn note(&self, raw: &Raw, resource: Resource) -> Result<()> {
        let now = Utc::now();
        let number = |name| raw.header(name).and_then(|v| v.parse::<i64>().ok());
        let headers = rate::Headers {
            limit: number("x-ratelimit-limit"),
            remaining: number("x-ratelimit-remaining"),
            reset: number("x-ratelimit-reset").and_then(|s| chrono::DateTime::from_timestamp(s, 0)),
            resource: raw.header("x-ratelimit-resource").and_then(Resource::named),
            retry_after: raw
                .header("retry-after")
                .and_then(|v| rate::retry_delay(v, now)),
        };
        let refused = match raw.status {
            429 => true,
            403 => {
                let message = error_summary(&raw.body).unwrap_or_default().to_lowercase();
                headers.retry_after.is_some()
                    || headers.remaining == Some(0)
                    || message.contains("rate limit")
                    || message.contains("abuse detection")
            }
            200 if resource == Resource::Graphql => refused_query(&raw.body),
            _ => false,
        };
        let limit = self
            .state
            .lock()
            .unwrap()
            .tracker
            .record(headers, resource, refused, now);
        limit.map_or(Ok(()), |l| Err(Error::RateLimited(l)))
    }

    pub(crate) fn send_raw(
        &self,
        request: Request,
    ) -> Result<(u16, ureq::http::HeaderMap, Vec<u8>)> {
        let mut response = self.respond(&request)?;
        let status = response.status().as_u16();
        let headers = response.headers().clone();
        let body = response
            .body_mut()
            .with_config()
            .limit(64 * 1024 * 1024)
            .read_to_vec()
            .map_err(|e| Error::Network(e.to_string()))?;
        let raw = Raw {
            status,
            headers,
            body,
        };
        self.note(&raw, Resource::of_path(&request.path))?;
        Ok((raw.status, raw.headers, raw.body))
    }

    /// Sends, and turns a refusal into what GitHub says about it.
    pub(crate) fn send(&self, request: Request) -> Result<Vec<u8>> {
        if let Some(result) = self.cli_request(&request) {
            return result;
        }
        let (status, _, body) = self.send_raw(request)?;
        validate(status, &body)?;
        Ok(body)
    }

    pub(crate) fn json(&self, request: Request) -> Result<Value> {
        let body = self.send(request)?;
        if body.is_empty() {
            return Ok(Value::Null);
        }
        serde_json::from_slice(&body).map_err(|_| api_error("Unexpected response from GitHub."))
    }

    pub(crate) fn get(&self, path: impl Into<String>) -> Result<Value> {
        self.json(Request::new("GET", path))
    }

    pub(crate) fn decode<T: serde::de::DeserializeOwned>(&self, request: Request) -> Result<T> {
        serde_json::from_slice(&self.send(request)?)
            .map_err(|_| api_error("Unexpected response from GitHub."))
    }

    /// Streams a file to `target`, reporting bytes as they arrive.
    pub(crate) fn download(&self, path: &str, target: &std::path::Path) -> Result<()> {
        let request = Request::new("GET", path);
        let mut response = self.respond(&request)?;
        let status = response.status().as_u16();
        if !(200..300).contains(&status) {
            let body = response.body_mut().read_to_vec().unwrap_or_default();
            return validate(status, &body);
        }
        let mut file = std::fs::File::create(target).map_err(|e| api_error(e.to_string()))?;
        let mut reader = response.body_mut().with_config().limit(u64::MAX).reader();
        let mut buffer = [0u8; 64 * 1024];
        loop {
            let read = reader
                .read(&mut buffer)
                .map_err(|e| Error::Network(e.to_string()))?;
            if read == 0 {
                return Ok(());
            }
            std::io::Write::write_all(&mut file, &buffer[..read])
                .map_err(|e| api_error(e.to_string()))?;
        }
    }

    /// Runs a query or mutation and gives its `data`.
    pub(crate) fn graphql(&self, query: &str, variables: Value) -> Result<Value> {
        let answer = self.graphql_answer(query, variables)?;
        let failures = answer["errors"].as_array().cloned().unwrap_or_default();
        // Mutations must not report success when GitHub returned any error. Queries may return
        // partial data (one SSO-protected organisation); keep what arrived.
        let mutation = query.trim_start().starts_with("mutation");
        let data = &answer["data"];
        if !data.is_null() && (!mutation || failures.is_empty()) {
            return Ok(data.clone());
        }
        let message = |f: &Value| {
            f["message"]
                .as_str()
                .unwrap_or("Unexpected response from GitHub.")
                .to_string()
        };
        if let Some(scope) = failures.iter().find(|f| f["type"] == "INSUFFICIENT_SCOPES") {
            return Err(Error::MissingScope(message(scope)));
        }
        Err(api_error(failures.first().map_or_else(
            || "Unexpected response from GitHub.".into(),
            message,
        )))
    }

    pub(crate) fn graphql_answer(&self, query: &str, variables: Value) -> Result<Value> {
        if let Some(result) = self.cli_query(query, &variables) {
            return result;
        }
        self.json(
            Request::new("POST", "/graphql")
                .body(json!({ "query": query, "variables": variables })),
        )
    }
}

pub(crate) fn validate(status: u16, body: &[u8]) -> Result<()> {
    match status {
        200..300 => Ok(()),
        401 => Err(Error::Unauthorized),
        _ => {
            Err(api_error(error_summary(body).unwrap_or_else(|| {
                format!("GitHub returned error {status}.")
            })))
        }
    }
}

/// GitHub's error answer. For refused writes the useful sentence is usually in `errors`.
fn error_summary(body: &[u8]) -> Option<String> {
    let value: Value = serde_json::from_slice(body).ok()?;
    let message = value["message"].as_str()?;
    let details: Vec<&str> = value["errors"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|e| e.as_str().or_else(|| e["message"].as_str()))
        .collect();
    Some(if details.is_empty() {
        message.to_string()
    } else {
        details.join(" ")
    })
}

fn refused_query(body: &[u8]) -> bool {
    let Ok(value) = serde_json::from_slice::<Value>(body) else {
        return false;
    };
    let limited = value["errors"].as_array().into_iter().flatten().any(|f| {
        f["type"]
            .as_str()
            .is_some_and(|t| t.starts_with("RATE_LIMIT"))
            || f["message"]
                .as_str()
                .is_some_and(|m| m.to_lowercase().contains("rate limit"))
    });
    limited
        && !value["data"]
            .as_object()
            .is_some_and(|d| d.values().any(|v| !v.is_null()))
}
