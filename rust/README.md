# PRimeRust

[PRime](https://github.com/ahadbukhari/PRime), a macOS app for GitHub pull requests, issues, workflow runs and projects, rewritten in Rust with [GPUI](https://crates.io/crates/gpui-kit). The Swift app is the original; this one installs beside it.

## Install

Download the disk image from the [latest release](https://github.com/ahadbukhari/PRimeRust/releases/latest) and drag PRimeRust to Applications. It runs on macOS 13 and later, on Apple silicon and Intel.

The app is ad hoc signed and not notarized, so macOS blocks it on first launch. To allow it, open System Settings → Privacy & Security and choose **Open Anyway**.

## Run

```bash
cargo run -- --demo
```

Leave out `--demo` to sign in to GitHub, with the browser or a classic token (`repo`, `workflow`, `read:org`, `project`, `notifications`).

## Build the app

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
```

```bash
./bundle.sh
```

This writes `target/PRimeRust.app`, universal and signed to run locally. `./package-dmg.sh` also writes a disk image to `dist/`. There is no CI, so nothing is built or released automatically.

## Check

```bash
cargo fmt && cargo clippy --all-targets && cargo test
```

## Beside the Swift app

- Its bundle id is `io.github.ahadbukhari.PRimeRust`, with its own data folders. You sign in once.
- On the first run it reads the Swift app's preferences and pending review comments, and never changes them.
- The updater looks at this repository's releases. It offers one with a later version that has a disk image attached.

## Daily work

- **Overview** groups loaded open PRs by failing checks, merge conflicts or requested changes, and reviews inactive for at least three days. Each group shows up to eight items.
- **⌘K** opens quick search. Type `>` or choose **Commands** to create a pull request or issue, refresh, open settings, save a search or check for updates.
- **Repositories → Saved Searches** stores named GitHub issue and PR queries. Open a name for the first page of matches, or save the same name again to edit the query.
- **Inbox** has a **…** button on each thread for local reminders and muting on GitHub. **Actions** applies read, done or snooze to all loaded matches and lets you wake individual threads. Reminders fire while the app is running or at the next connected launch.
- Conversation comments, new issue titles and descriptions, and new PR titles and descriptions are saved on this Mac. Reopen the same item, repository or branch pair to resume. Submitted drafts are cleared. Signing out clears these drafts and reminders. A new PR uses the default repository template, falling back to the first available template.
- **Commits** shows parent lanes. **Insights** calculates open issue count, PR outcomes and average time to first non-author review from the latest 50 PRs and up to 50 reviews per PR.
- **Actions → Run workflow** checks the default branch for manual triggers. Open a job to follow steps and available logs every ten seconds. Active output appears newest first. **Jump to errors** extracts numbered failure context, including errors before the visible tail. Some jobs publish logs only after completion.
- **Releases → Release builds** lists up to 100 release-triggered runs separately from general CI history.

## Pull request tools

Open **Tools** in a pull request header.

- **Changes since my last review** compares the last submitted review commit to the loaded head. A rewritten history requires a full review. The comparison shows up to 300 files and 2,000 diff lines.
- **Summarize** and **Review** require Ollama running on this Mac with an installed local model. Each request sends up to 24,000 characters of loaded PR context to the loopback service on port 11434. Check the result before sharing. The app never posts it automatically.
- **Check out locally** fetches the PR into a fresh folder under `~/PRime Checkouts` using the system Git credential helper. Pick Terminal, Visual Studio Code or Cursor. Private repositories need Git access separately from the app token.
- **Resolve conflicts locally** merges the base into that isolated branch without committing. Edit text files up to 512 KiB and save to stage each resolution. For deleted, linked, binary or larger files, open Terminal. Review, commit and push manually. Checkout folders remain on disk.

## GitHub Enterprise Server

Enter the server hostname and its personal access token on the sign-in page. Use an HTTPS server on the default port. Browser sign-in and app updates use GitHub.com. Only one account is connected at a time. Features depend on server version and permissions.

## Layout

| Path | Contents |
| --- | --- |
| `src/github` | GraphQL and REST client, sign-in |
| `src/app` | State, loading, session |
| `src/ui` | The window, its pages and the menu bar panel |
| `src/model.rs`, `src/diff.rs`, `src/syntax.rs` | Data, diffs, colouring |
| `gen_queries.py` | Copies the GraphQL queries out of a PRime checkout into `src/queries.rs` |
