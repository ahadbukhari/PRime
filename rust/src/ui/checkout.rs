//! Isolated checkouts use the user's Git credential helper, never the app token.
use super::controls::muted;
use super::form::{entry, Ask};
use super::tools::Report;
use crate::app::Main;
use crate::github::{api_error, Error};
use crate::model::{is_repository_name, WorkItem};
use gpui_kit::*;
use std::{
    fs,
    os::unix::fs::DirBuilderExt,
    path::{Path, PathBuf},
    process::Command,
};

#[derive(Clone)]
pub(super) struct Checkout {
    root: PathBuf,
    files: Vec<String>,
    message: String,
}
fn git(root: &Path, args: &[&str]) -> Result<String, Error> {
    let result = Command::new("/usr/bin/git")
        .current_dir(root)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE")
        .args([
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "rerere.enabled=false",
            "--literal-pathspecs",
        ])
        .args(args)
        .output()
        .map_err(|e| api_error(e.to_string()))?;
    if !result.status.success() {
        return Err(api_error(format!(
            "Git failed in {}. {} {}",
            root.display(),
            String::from_utf8_lossy(&result.stderr),
            String::from_utf8_lossy(&result.stdout)
        )));
    }
    String::from_utf8(result.stdout).map_err(|_| api_error("Git returned a non-UTF-8 path."))
}
fn conflicts(root: &Path) -> Result<Vec<String>, Error> {
    Ok(
        git(root, &["diff", "--name-only", "--diff-filter=U", "-z"])?
            .split_terminator('\0')
            .map(String::from)
            .collect(),
    )
}
fn read(root: &Path, name: &str) -> Result<String, Error> {
    let path = root.join(name);
    let bad = || api_error("Use your editor for binary, deleted, linked or large files.");
    if !Path::new(name)
        .components()
        .all(|c| matches!(c, std::path::Component::Normal(_)))
        || path.canonicalize().ok().as_ref() != Some(&path)
    {
        return Err(bad());
    }
    let m = fs::symlink_metadata(&path).map_err(|_| bad())?;
    if !m.is_file() || m.len() > 512 * 1024 {
        return Err(bad());
    }
    fs::read_to_string(path)
        .ok()
        .filter(|s| !s.contains('\0'))
        .ok_or_else(bad)
}
fn markers(text: &str) -> bool {
    text.lines().any(|l| {
        ["<<<<<<<", "=======", ">>>>>>>", "|||||||"]
            .iter()
            .any(|m| l.starts_with(m))
    })
}
fn launch(root: &Path, app: &str) -> Result<(), Error> {
    if Command::new("/usr/bin/open")
        .arg("-a")
        .arg(app)
        .arg(root)
        .status()
        .is_ok_and(|s| s.success())
    {
        Ok(())
    } else {
        Err(api_error(format!(
            "Couldn’t open {app}. Checkout at {}",
            root.display()
        )))
    }
}
fn create(item: &WorkItem, merge: bool, app: &str, host: &str) -> Result<Report, Error> {
    if !is_repository_name(&item.repo) || item.number <= 0 {
        return Err(api_error("Invalid pull request."));
    }
    let base = item
        .base_branch
        .as_deref()
        .ok_or_else(|| api_error("Missing base branch."))?;
    let parent = crate::persist::home().join("PRimeRust Checkouts");
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&parent)
        .map_err(|e| api_error(e.to_string()))?;
    let folder = parent.join(format!(
        "{}-pr-{}-{}",
        item.repo.replace('/', "-"),
        item.number,
        chrono::Utc::now().timestamp_micros()
    ));
    fs::DirBuilder::new()
        .mode(0o700)
        .create(&folder)
        .map_err(|e| api_error(e.to_string()))?;
    let root = folder
        .canonicalize()
        .map_err(|e| api_error(e.to_string()))?;
    git(&root, &["init", "-q"])?;
    git(
        &root,
        &[
            "remote",
            "add",
            "origin",
            &format!("https://{host}/{}.git", item.repo),
        ],
    )?;
    let branch = format!("pr-{}", item.number);
    let pull = format!("refs/pull/{}/head:refs/heads/{branch}", item.number);
    let target = format!("refs/heads/{base}");
    git(&root, &["check-ref-format", &target])?;
    let base_ref = format!("{target}:refs/remotes/origin/{base}");
    let mut args = vec!["fetch", "--no-tags", "origin", &pull];
    if merge {
        args.push(&base_ref)
    }
    git(&root, &args)?;
    let sha = git(&root, &["rev-parse", &format!("refs/heads/{branch}")])?;
    if item.head_sha.as_deref() != Some(sha.trim()) {
        return Err(api_error("PR head changed. Refresh before checking out."));
    }
    git(&root, &["checkout", &branch])?;
    let mut message = format!("On local branch {branch}. No changes published.");
    if merge {
        let result = git(
            &root,
            &[
                "-c",
                "user.name=PRimeRust",
                "-c",
                "user.email=local@localhost",
                "merge",
                "--no-commit",
                "--no-ff",
                &format!("refs/remotes/origin/{base}"),
            ],
        );
        if conflicts(&root)?.is_empty() {
            result?;
        }
        message = format!(
            "Merged {base} into {branch} locally. Review the staged changes before committing."
        );
    }
    if app != "PRimeRust" {
        launch(&root, app)?;
    }
    Ok(Report::Conflicts(Checkout {
        files: conflicts(&root)?,
        root,
        message,
    }))
}
impl Main {
    pub(super) fn checkout(
        &mut self,
        item: &WorkItem,
        merge: bool,
        w: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let item = item.clone();
        let mut apps = vec!["Terminal", "Visual Studio Code", "Cursor"];
        if merge {
            apps.insert(0, "PRimeRust");
        }
        let selected = apps[0].to_owned();
        let title = if merge {
            "Resolve merge conflicts"
        } else {
            "Check out pull request"
        };
        let operation = if merge {
            "Merge its base locally without committing. "
        } else {
            ""
        };
        let description=format!("Fetch {} into a new folder under ~/PRimeRust Checkouts using your Git credentials. {operation}Only open code you trust.",item.reference());
        let choices = apps.into_iter().map(|a| (a.into(), a.into())).collect();
        self.ask(
            title,
            "Check out",
            description,
            vec![Ask::Pick("Open in".into(), choices, selected)],
            w,
            cx,
            move |this, a, cx| {
                let item = item.clone();
                let app = a[0].clone();
                let host = crate::github::web_host();
                this.task("Checking out pull request", cx, move |_| {
                    create(&item, merge, &app, &host)
                })
            },
        )
    }
    pub(super) fn conflict_rows(
        &mut self,
        checkout: &Checkout,
        rows: &mut Vec<AnyElement>,
        cx: &mut Context<Self>,
    ) -> String {
        rows.push(muted(checkout.root.display().to_string()).into_any_element());
        let folder = checkout.root.clone();
        rows.push(
            self.small("terminal", "Open Terminal", cx, move |this, _, _| {
                if let Err(e) = launch(&folder, "Terminal") {
                    this.sheet_failed(e.to_string())
                }
            }),
        );
        if checkout.files.is_empty() {
            rows.push(muted(checkout.message.clone()).into_any_element());
            return "Local checkout".into();
        }
        for (i, name) in checkout.files.iter().enumerate() {
            let file = name.clone();
            let state = checkout.clone();
            let edit = self.small(("resolve", i), "Edit", cx, move |this, w, cx| {
                this.edit_conflict(state.clone(), file.clone(), w, cx);
            });
            rows.push(entry(name.clone(), String::new(), vec![edit]).into_any_element());
        }
        format!("{} unresolved files", checkout.files.len())
    }

    fn edit_conflict(
        &mut self,
        state: Checkout,
        file: String,
        w: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let original = match read(&state.root, &file) {
            Ok(s) => s,
            Err(e) => return self.sheet_failed(e.to_string()),
        };
        self.ask(
            file.clone(),
            "Save and stage",
            "Edit the merged text and remove all conflict markers. Changes stay in this checkout.",
            vec![Ask::Area("Resolution", original.clone())],
            w,
            cx,
            move |this, a, cx| {
                if markers(&a[0]) {
                    return this.sheet_failed("Remove all conflict markers before staging.");
                }
                let state = state.clone();
                let file = file.clone();
                let original = original.clone();
                this.task("Staging resolution", cx, move |_| {
                    stage(state, &file, &original, &a[0]).map(Report::Conflicts)
                })
            },
        );
        if let Some(f) = self.sheet_form() {
            f.tall = true
        }
    }
}

fn stage(
    mut state: Checkout,
    file: &str,
    original: &str,
    resolution: &str,
) -> Result<Checkout, Error> {
    if markers(resolution)
        || !conflicts(&state.root)?.iter().any(|p| p == file)
        || read(&state.root, file)? != original
    {
        return Err(api_error(
            "Unresolved markers or file changed outside PRimeRust. Nothing written.",
        ));
    }
    fs::write(state.root.join(file), resolution).map_err(|e| api_error(e.to_string()))?;
    git(&state.root, &["add", "--", file])?;
    state.files = conflicts(&state.root)?;
    Ok(state)
}

#[cfg(test)]
mod tests {
    use super::{conflicts, git, read, stage, Checkout};
    use std::fs;
    #[test]
    fn resolve_local_merge() {
        let dir = std::env::temp_dir().join(format!(
            "primerust-test-{}-{}",
            std::process::id(),
            chrono::Utc::now().timestamp_micros()
        ));
        fs::create_dir(&dir).unwrap();
        let root = dir.canonicalize().unwrap();
        let run = |args: &[&str]| git(&root, args).unwrap();
        run(&["init", "-b", "base"]);
        run(&["config", "user.name", "PRimeRust test"]);
        run(&["config", "user.email", "test@localhost"]);
        run(&["config", "commit.gpgsign", "false"]);
        let file = "a file.txt";
        let commit = |text: &str| {
            fs::write(root.join(file), text).unwrap();
            run(&["add", "--", file]);
            run(&["commit", "-m", text]);
        };
        commit("start");
        run(&["checkout", "-b", "feature"]);
        commit("feature");
        run(&["checkout", "base"]);
        commit("base");
        assert!(git(&root, &["merge", "--no-commit", "feature"]).is_err());
        let state = Checkout {
            root: root.clone(),
            files: conflicts(&root).unwrap(),
            message: String::new(),
        };
        assert_eq!(state.files, [file]);
        let original = read(&root, file).unwrap();
        assert!(stage(state.clone(), file, &original, &original).is_err());
        assert!(read(&root, "../outside").is_err());
        assert!(stage(state.clone(), file, "stale", "resolved").is_err());
        assert_eq!(read(&root, file).unwrap(), original);
        assert!(stage(state, file, &original, "resolved")
            .unwrap()
            .files
            .is_empty());
        assert_eq!(run(&["show", ":a file.txt"]), "resolved");
        fs::remove_dir_all(dir).unwrap();
    }
}
