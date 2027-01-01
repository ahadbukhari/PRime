//! Route repositories missing from the app connection through the same user’s GitHub CLI.
use super::{api_error, parse::*, Client, Request, Result};
use crate::{model::Repo, queries};
use serde_json::{json, Value};
use std::collections::HashSet;
use std::io::Write;
use std::process::{Command, Stdio};

#[derive(Default)]
pub(super) struct Supplement {
    login: String,
    names: HashSet<String>,
    items: std::collections::HashMap<String, String>,
}

fn api(request: &Request) -> Result<Vec<u8>> {
    let json = request.body.as_ref().map(|v| v.to_string().into_bytes());
    let input = request.upload.as_ref().or(json.as_ref());
    let executable = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
        .into_iter()
        .find(|path| std::path::Path::new(path).is_file())
        .ok_or_else(|| api_error("GitHub CLI is unavailable."))?;
    run(executable, request, input.map(Vec::as_slice))
}

fn command(executable: &str, request: &Request) -> Result<Command> {
    let endpoint = if request.upload.is_some() {
        super::api_url("", &request.path, true)?
    } else {
        request.path.clone()
    };
    let mut cmd = Command::new(executable);
    cmd.env("GH_PROMPT_DISABLED", "1")
        .args([
            "api",
            "--hostname",
            "github.com",
            "--method",
            request.method,
            "-H",
            &format!("Accept: {}", request.accept),
        ])
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    if let Some((name, value)) = &request.extra {
        cmd.args(["-H", &format!("{name}: {value}")]);
    }
    if request.upload.is_some() {
        cmd.args(["-H", "Content-Type: application/octet-stream"]);
    }
    if request.body.is_some() || request.upload.is_some() {
        cmd.args(["--input", "-"]).stdin(Stdio::piped());
    } else {
        cmd.stdin(Stdio::null());
    }
    cmd.arg(endpoint);
    Ok(cmd)
}

fn run(executable: &str, request: &Request, input: Option<&[u8]>) -> Result<Vec<u8>> {
    let failed = || {
        api_error("GitHub CLI could not complete this request. Check your account and repository permissions.")
    };
    let mut child = command(executable, request)?
        .spawn()
        .map_err(|_| failed())?;
    if let Some(body) = input {
        let mut stdin = child.stdin.take().ok_or_else(failed)?;
        if stdin.write_all(body).is_err() {
            let _ = child.wait();
            return Err(failed());
        }
    }
    let output = child.wait_with_output().map_err(|_| failed())?;
    if !output.status.success() {
        if request.path == "graphql"
            && serde_json::from_slice::<Value>(&output.stdout).is_ok_and(|v| v["errors"].is_array())
        {
            return Ok(output.stdout);
        }
        if let Some(message) = super::error_summary(&output.stdout) {
            return Err(api_error(message));
        }
        return Err(failed());
    }
    Ok(output.stdout)
}

fn query(login: &str, doc: &str, variables: &Value) -> Result<Value> {
    // Check the viewer in the same request, including after a CLI account switch.
    let doc = doc.replacen('{', "{ cliViewer: viewer { login } ", 1);
    let answer = graphql(&doc, variables)?;
    if login.is_empty() || answer["data"]["cliViewer"]["login"] != login {
        return Err(api_error("GitHub CLI is signed in to a different account."));
    }
    Ok(answer)
}

fn graphql(doc: &str, variables: &Value) -> Result<Value> {
    let request = Request::new("POST", "graphql").body(json!({"query":doc, "variables":variables}));
    let bytes = api(&request)?;
    let answer: Value =
        serde_json::from_slice(&bytes).map_err(|_| api_error("Invalid CLI response."))?;
    Ok(answer)
}

fn verify_account(login: &str) -> Result<()> {
    query(login, queries::VIEWER, &json!({})).map(drop)
}

fn rest_repo(path: &str) -> Option<String> {
    let mut parts = path
        .strip_prefix("/repos/")
        .or_else(|| path.strip_prefix("/user/starred/"))?
        .split(['/', '?']);
    let name = format!("{}/{}", parts.next()?, parts.next()?);
    crate::model::is_repository_name(&name).then_some(name)
}

fn directory(login: &str) -> Result<Vec<Repo>> {
    let mut repos = Vec::new();
    let mut cursor = None;
    for _ in 0..10 {
        let answer = query(login, queries::REPOSITORIES, &json!({"cursor":cursor}))?;
        let page = &answer["data"]["viewer"]["repositories"];
        repos.extend(nodes(page).filter_map(repo));
        cursor = next(page);
        if cursor.is_none() {
            break;
        }
    }
    Ok(repos)
}

impl Supplement {
    fn merge(login: &str, repos: &mut Vec<Repo>, extra: Vec<Repo>) -> Self {
        let mut known: HashSet<_> = repos.iter().map(|r| r.id.clone()).collect();
        let mut names = HashSet::new();
        for mut repo in extra {
            if known.insert(repo.id.clone()) {
                repo.via_cli = true;
                names.insert(repo.full_name.to_ascii_lowercase());
                repos.push(repo);
            }
        }
        repos.sort_by_key(|r| std::cmp::Reverse(r.pushed_at));
        Self {
            login: login.into(),
            names,
            items: Default::default(),
        }
    }
}

impl Client {
    pub(super) fn supplement(&self, login: &str, repos: &mut Vec<Repo>) {
        if login.is_empty() || !self.credential().host.is_empty() {
            return;
        }
        let extra = directory(login).unwrap_or_default();
        let mut updated = Supplement::merge(login, repos, extra);
        let mut state = self.state.lock().unwrap();
        if state.cli.login == login {
            updated.items = std::mem::take(&mut state.cli.items);
            updated.items.retain(|_, name| updated.names.contains(name));
        }
        state.cli = updated;
    }

    pub fn restore_cli_repos(&self, login: &str, repos: &[Repo]) {
        if login.is_empty() || !self.credential().host.is_empty() {
            return;
        }
        self.state.lock().unwrap().cli = Supplement {
            login: login.into(),
            items: Default::default(),
            names: repos
                .iter()
                .filter(|r| r.via_cli)
                .map(|r| r.full_name.to_ascii_lowercase())
                .collect(),
        };
    }

    pub(super) fn cli_issue_batch(
        &self,
        repos: &[&Repo],
        doc: &str,
        variables: &Value,
    ) -> Result<Value> {
        let login = self
            .cli_login(&repos[0].full_name)
            .ok_or_else(|| api_error("Refresh GitHub CLI access."))?;
        if !repos
            .iter()
            .all(|r| self.cli_login(&r.full_name).as_ref() == Some(&login))
        {
            return Err(api_error(
                "Repository access changed. Refresh and try again.",
            ));
        }
        let mut answer = query(&login, doc, variables)?;
        let mut state = self.state.lock().unwrap();
        for node in answer["data"]["nodes"].as_array().into_iter().flatten() {
            if let Some(name) = node["nameWithOwner"].as_str() {
                remember_nodes(node, &name.to_ascii_lowercase(), &mut state.cli.items);
            }
        }
        Ok(answer["data"].take())
    }

    fn cli_login(&self, name: &str) -> Option<String> {
        let state = self.state.lock().unwrap();
        state
            .cli
            .names
            .contains(&name.to_ascii_lowercase())
            .then(|| state.cli.login.clone())
    }

    fn graphql_repo(&self, doc: &str, vars: &Value) -> Option<String> {
        if doc == queries::SEARCH {
            return Some(
                vars["q"]
                    .as_str()?
                    .split_whitespace()
                    .next()?
                    .strip_prefix("repo:")?
                    .to_owned(),
            );
        }
        if let (Some(owner), Some(name)) = (vars["owner"].as_str(), vars["name"].as_str()) {
            return Some(format!("{owner}/{name}"));
        }
        let input = &vars["input"];
        if let Some(repo) = input["branch"]["repositoryNameWithOwner"].as_str() {
            return Some(repo.into());
        }
        let state = self.state.lock().unwrap();
        [
            &vars["id"],
            &vars["thread"],
            &vars["subject"],
            &vars["pull"],
            &input["repositoryId"],
            &input["issueId"],
            &input["discussionId"],
            &input["subjectId"],
        ]
        .into_iter()
        .filter_map(Value::as_str)
        .find_map(|id| state.cli.items.get(id).cloned())
    }

    pub(super) fn cli_query(&self, doc: &str, vars: &Value) -> Option<Result<Value>> {
        let name = self.graphql_repo(doc, vars)?.to_ascii_lowercase();
        let login = self.cli_login(&name)?;
        // A mutation can't include a viewer query. Check the active account
        // before sending, and never replay a failed write on another connection.
        let result = if doc.trim_start().starts_with("mutation") {
            verify_account(&login).and_then(|_| graphql(doc, vars))
        } else {
            query(&login, doc, vars)
        };
        if let Ok(answer) = &result {
            let mut state = self.state.lock().unwrap();
            remember_nodes(&answer["data"], &name, &mut state.cli.items);
        }
        Some(result)
    }

    pub(super) fn cli_request(&self, req: &Request) -> Option<Result<Vec<u8>>> {
        let name = rest_repo(&req.path)?.to_ascii_lowercase();
        let login = self.cli_login(&name)?;
        let result = verify_account(&login).and_then(|_| api(req));
        if req.method == "POST" {
            if let Ok(bytes) = &result {
                if let Ok(value) = serde_json::from_slice::<Value>(bytes) {
                    if let Some(id) = opt(&value["node_id"]) {
                        self.state.lock().unwrap().cli.items.insert(id, name);
                    }
                }
            }
        }
        Some(result)
    }
}

// GitHub uses opaque node IDs for edits, replies and reactions. Ignore
// linked objects in other repositories and unrelated people or organizations.
fn remember_nodes(
    value: &Value,
    repo: &str,
    items: &mut std::collections::HashMap<String, String>,
) {
    match value {
        Value::Array(values) => {
            for v in values {
                remember_nodes(v, repo, items);
            }
        }
        Value::Object(map) => {
            if value["repository"]["nameWithOwner"]
                .as_str()
                .or_else(|| value["nameWithOwner"].as_str())
                .is_some_and(|name| !name.eq_ignore_ascii_case(repo))
            {
                return;
            }
            if !map.contains_key("login") {
                if let Some(id) = opt(&value["id"]) {
                    items.insert(id, repo.to_owned());
                }
            }
            for (key, child) in map {
                if !matches!(
                    key.as_str(),
                    "source" | "headRepository" | "parent" | "author" | "actor"
                ) {
                    remember_nodes(child, repo, items);
                }
            }
        }
        _ => {}
    }
}

#[test]
fn only_new_repositories_use_cli() {
    let repo = |id: &str, name: &str| Repo {
        id: id.into(),
        full_name: name.into(),
        ..Default::default()
    };
    let mut primary = vec![repo("1", "org/base")];
    let other = repo("2", "Org/Extra");
    let source = Supplement::merge(
        "viewer",
        &mut primary,
        vec![repo("1", "org/base"), other.clone(), other],
    );
    assert_eq!(primary.len(), 2);
    assert_eq!(source.names, HashSet::from(["org/extra".into()]));
}

#[test]
fn routes_repository_writes_without_matching_another_repo() {
    let client = Client::new(super::Credential::default());
    client.restore_cli_repos(
        "viewer",
        &[Repo {
            full_name: "Org/Extra".into(),
            via_cli: true,
            ..Default::default()
        }],
    );
    for path in [
        "/repos/org/extra/issues",
        "/repos/org/extra/git/refs",
        "/user/starred/org/extra",
    ] {
        assert_eq!(
            client.cli_login(&rest_repo(path).unwrap()).as_deref(),
            Some("viewer")
        );
    }
    assert!(client
        .cli_request(&Request::new("POST", "/repos/org/extra-other/issues"))
        .is_none());
    assert!(client
        .cli_request(&Request::new("POST", "/user/repos"))
        .is_none());
    let vars = json!({"input":{"branch":{"repositoryNameWithOwner":"org/extra"}}});
    assert_eq!(
        client.graphql_repo("mutation", &vars).as_deref(),
        Some("org/extra")
    );
    let data = json!({"node":{"id":"issue","timelineItems":{"nodes":[{"id":"comment"}]},"source":{"id":"other"}}});
    remember_nodes(
        &data,
        "org/extra",
        &mut client.state.lock().unwrap().cli.items,
    );
    assert_eq!(
        client
            .graphql_repo("mutation", &json!({"subject":"comment"}))
            .as_deref(),
        Some("org/extra")
    );
    assert!(client
        .graphql_repo("mutation", &json!({"id":"other"}))
        .is_none());
}

#[test]
fn cli_command_preserves_methods_and_keeps_bodies_off_command_line() {
    for method in ["POST", "PATCH", "PUT", "DELETE"] {
        let req = Request::new(method, "/repos/org/project/issues/3")
            .body(json!({"body":"private comment"}));
        let cmd = command("gh", &req).unwrap();
        let args: Vec<_> = cmd.get_args().map(|a| a.to_str().unwrap()).collect();
        assert!(args.windows(2).any(|pair| pair == ["--method", method]));
        assert!(args.windows(2).any(|pair| pair == ["--input", "-"]));
        assert!(!args.join(" ").contains("private comment"));
        assert_eq!(args.last().copied(), Some(req.path.as_str()));
    }
}
