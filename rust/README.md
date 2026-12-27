# PRimeRust

[PRime](https://github.com/ahadbukhari/PRime), a macOS app for GitHub pull requests, issues, workflow runs and projects, rewritten in Rust with [GPUI](https://crates.io/crates/gpui-kit). The Swift app is the original; this one installs beside it.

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
- The updater looks at this repository's releases. There are none, so it reports that the app is up to date.

## Not yet the same

Not every detail of the Swift app is here: workflows without a manual trigger are not marked, and there is no separate release-only run history. Little has been run against a real GitHub account: screens have been checked in demo mode.

## Layout

| Path | Contents |
| --- | --- |
| `src/github` | GraphQL and REST client, sign-in |
| `src/app` | State, loading, session |
| `src/ui` | The window, its pages and the menu bar panel |
| `src/model.rs`, `src/diff.rs`, `src/syntax.rs` | Data, diffs, colouring |
| `gen_queries.py` | Copies the GraphQL queries out of a PRime checkout into `src/queries.rs` |
