<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png">
    <img src="docs/icon.png" alt="PRime app icon" width="128" height="128">
  </picture>
</p>

# PRime

A lightweight, native macOS app for your GitHub work: repositories, pull requests, issues, Projects boards and Actions workflows in one window. Written in SwiftUI with no third-party dependencies.

## Features

- **Pull requests and issues**, grouped by repository: review requests, your own, assigned, in your repositories, and involving you
- **Review in the app**: description, diffs and a full conversation timeline with commits, events, inline code threads, reviewers and checks; comment with a Markdown preview, quote, react, approve, request changes, close and reopen
- **Read diffs**: unified or side by side, with changed words marked within a line, **Hide Whitespace** to leave out changes that only move it, syntax highlighting for common languages, a file tree with a filter, and the whole window for the diff when you want it. Long diffs are built only as they scroll into view, and large or generated files wait for **Load Diff**
- **Track what you've viewed**: tick files off as you go; the ticks are the same ones GitHub shows, and a file changed since you viewed it says so
- **Nothing cut off in silence**: long pull requests and lists say what isn't loaded yet. Load more open pull requests and issues (50 at a time, up to 500), changed files (300 at a time; GitHub lists up to 3,000), older conversation history and older code threads. Diffs over 600 lines have **Show more lines**, and where PRime can't load the rest, such as checks beyond the first 60, it says so and links to GitHub
- **Comment on code**: comment on a line or range of the diff, post it at once or collect several into one review with a verdict; reply to threads and resolve them. Pending comments are kept until you submit or discard them
- **Sidebar in three areas** (Activity, Code, Projects buttons at its top; ⌘1–⌘3) with direct links to recent repositories and failing or running workflows, plus back and forward (⌘[ and ⌘])
- **Open, merged and closed**: switch any pull request list to older ones and load further back
- **All pull requests of a repository:** pick one above any pull request list to see its open, merged and closed pull requests
- **Create pull requests** from any pushed branch, with the commits and files it brings, a suggested title, Markdown preview and drafts (⇧⌘N)
- **Merge** with a merge commit, squash or rebase, limited to what the repository allows
- **Manage pull requests**: request and remove reviewers and teams, edit labels, assignees and the title, mark a draft ready for review or turn a pull request back into a draft, update the branch from its base, and enable or disable auto-merge. Only what the repository and your permissions allow is shown
- **Notification inbox**: grouped by repository, filtered by unread or reason; mark read or done, with alerts for new mentions and review requests
- **Browse code** as on github.com: a repository opens on its folders and files, with each one's last commit and the folder's README. Switch branches, follow the path back up, and read files with line numbers, syntax colouring, Markdown preview and pictures
- **Quick open (⌘K)**: jump to any loaded repository, pull request or issue, or search all of GitHub, entirely from the keyboard
- **Repositories** with open pull requests, issues and workflow runs; create issues
- **Releases**: browse releases and their builds, draft or publish new ones, with GitHub's generated notes
- **Workflows (GitHub Actions)**: runs across your 20 most recently pushed repositories, jobs, steps and logs; download a run's artifacts (the first 100) to your Downloads folder; re-run, cancel and manually dispatch
- **Projects**: kanban boards with drag and drop between statuses, and an overview with the project README, progress by status, contributors and repositories
- Menu bar item and notifications for new pull requests; click a notification to open its pull request or issue, even with the window closed (when signed out, it opens on GitHub)
- Opens with what you last saw: lists, repositories, projects, runs and the inbox are kept on disk and shown at launch while PRime refreshes them
- Near-live updates: PRime asks GitHub about once a minute whether there are new notifications, using conditional requests, and reloads only when there are
- Stays within GitHub's rate limits: when GitHub says to wait, PRime shows when it will try again and sends nothing it was told to hold back. Background refreshing slows down while little of your allowance is left
- Updates itself from GitHub releases, automatically or with **PRime → Check for Updates…**, showing download progress in the sidebar and in Settings
- Opens at login if you turn that on in Settings
- Follows the macOS light or dark theme, or pick one in Settings

## Requirements

- macOS 26.0 or later
- Xcode 27.2 or later

## Build and run

```bash
open PRime.xcodeproj
```

Then press ⌘R.

## Tests

Press ⌘U in Xcode, or run:

```bash
xcodebuild test -project PRime.xcodeproj -scheme PRime -destination 'platform=macOS'
```

The unit tests in `PRimeTests` use Swift Testing, and are run locally; no workflow runs them. They never reach GitHub: requests go to a stub `URLProtocol`. They run inside a debug build of the app, which then doesn't look in your Keychain or sign in.

## Install

Download the disk image from the [latest release](https://github.com/ahadbukhari/PRime/releases/latest), open it and drag PRime onto Applications. Or build the same image yourself, written to `dist/PRime-<version>.dmg`:

```bash
scripts/build-dmg.sh
```

A build without a Developer ID (see [Signing releases](#signing-releases)) is signed to run locally and is not notarized, so macOS blocks a downloaded copy the first time until you allow it in System Settings → Privacy & Security.

## Updates

Packaged builds check GitHub for a newer release after launch and every six hours (turn this off in Settings). Installing downloads the disk image, checks it against the SHA-256 checksum GitHub publishes, replaces the app and relaunches. The updater does not check who signed the download, so that checksum and HTTPS are what you are trusting. Without a Developer ID, macOS may ask once after each update to let PRime use its saved Keychain token.

To replace itself, PRime runs without the App Sandbox, with the hardened runtime enabled.

## Signing releases

The release workflow signs with a Developer ID and notarizes when the repository has these [Actions secrets](https://docs.github.com/actions/security-guides/using-secrets-in-github-actions). It needs an [Apple Developer Program](https://developer.apple.com/programs/) membership.

| Secret | What goes in it |
| --- | --- |
| `MACOS_CERTIFICATE` | A **Developer ID Application** certificate and its private key, exported from Keychain Access as a `.p12`, then base64 encoded |
| `MACOS_CERTIFICATE_PASSWORD` | The password you gave that `.p12` |
| `NOTARY_KEY` | The contents of an App Store Connect team API key (`.p8`) |
| `NOTARY_KEY_ID` | That key's ID |
| `NOTARY_ISSUER_ID` | The issuer ID shown above the list of keys |

1. In Xcode, open **Settings → Accounts**, select your team, then **Manage Certificates… → + → Developer ID Application**.
2. In Keychain Access, under **My Certificates**, export that certificate as a `.p12` with a password.
3. Run `base64 -i certificate.p12 | gh secret set MACOS_CERTIFICATE`, then `gh secret set MACOS_CERTIFICATE_PASSWORD`.
4. In App Store Connect, open **Users and Access → Integrations → App Store Connect API**, create a team key with the **Developer** role and download it.
5. Run `gh secret set NOTARY_KEY < AuthKey_XXXX.p8`, then `gh secret set NOTARY_KEY_ID` and `gh secret set NOTARY_ISSUER_ID`.
6. Delete the exported `.p12`, and keep the `.p8` somewhere safe.

The first update to a signed build asks for the Keychain once more; choose **Always Allow**.

## Versioning and releases

PRime uses [semantic versioning](https://semver.org). Pull requests are merged into `develop`, and no workflow runs for them. To ship a version, do it all from PRime: open a pull request from `develop` into `main` (**New Pull Request**) and merge it, then open the repository's **Releases** tab and click **Make Release**. The tag (for example `v1.1.0`, prefilled as the next patch) sets the app's version. Making the release runs the [release workflow](.github/workflows/build.yml), which builds the app and attaches the disk image. The app offers the update once the image is attached.

The tag may carry a build number (`v1.1.0-20`); without one, the build number is the commit count.

### Changelog

Leave the release description empty and the workflow writes it: the entry for that version in [CHANGELOG.md](CHANGELOG.md), if there is one, followed by the pull requests merged since the previous release. Label a pull request `enhancement`, `bug` or `skip-changelog` to group or hide it.

To add hand-written highlights, start the entry before releasing, fill it in and merge it:

```bash
scripts/version.sh bump minor
```

This also sets the version that local builds use.

## Connecting your account

PRime uses a [classic personal access token](https://github.com/settings/tokens/new?scopes=repo,read:org,project&description=PRime) with these scopes:

| Scope | Used for |
| --- | --- |
| `repo` | Repositories, pull requests, issues and workflows |
| `read:org` | Organization repositories and projects |
| `project` | Projects boards |

The token is stored in your macOS Keychain and is only sent to `api.github.com`. PRime makes no assumption about a token's length or format, so GitHub's longer [stateless installation tokens](https://github.blog/changelog/2026-10-02-stateless-github-app-installation-tokens-rolled-out/) are stored and sent unchanged.

The last loaded lists and inbox, including titles and descriptions from private repositories, are saved in `~/Library/Caches` in a file only your user can read. It never holds the token, is shown only with the token it was read with, and is deleted when you sign out or connect another token.

### Browser sign-in

PRime can also sign in through the browser with GitHub's device flow: it shows a code, you enter it on github.com, and no token has to be created or pasted. The button appears once the build has an OAuth app to sign in as:

1. [Register an OAuth app](https://github.com/settings/applications/new). GitHub requires a callback address, but PRime doesn't use it, so the repository's address will do.
2. On the app's page, turn on **Enable Device Flow**.
3. Put its client ID in `appClientID` in [DeviceSignIn.swift](PRime/Services/DeviceSignIn.swift). The ID is public; don't add a client secret.

It asks for the same scopes as above, and what it receives is kept in your Keychain like a pasted token. If the OAuth app issues tokens that expire (GitHub's default for new apps), PRime keeps the refresh token too and renews the access token by itself.

## Demo mode

Debug builds can show sample data without a token: add `--demo` to the scheme's launch arguments. Actions that would change anything on GitHub are turned off; "viewed" ticks change on screen only. In ⌘K, searching GitHub is imitated; type `ratelimit` or `searcherror` to see how those answers look.

## Quick open

Press ⌘K (or **View → Quick Open…**) and type a name, a title or a number such as `#142` or `website#311`. With nothing typed it lists recent repositories and recently updated items.

| Key | Does |
| --- | --- |
| ↑ ↓ | Choose a result |
| ↩ | Open it; back (⌘[) returns to where you were |
| ⌘↩ | Open it on GitHub |
| esc | Close |

"Loaded" means what PRime has in memory: your repositories, the sidebar lists, and anything seen on a repository page, project board or history list. From three characters, PRime also searches all of GitHub once typing pauses. You can use search qualifiers such as `is:pr` or `repo:owner/name`, or name one item as `owner/name#12`. To stay inside GitHub's search limit, PRime sends at most 20 searches a minute, remembers answers for two minutes, and if GitHub asks it to wait, shows a countdown and searches again by itself.

## Browsing code

PRime reads one folder at a time from the default branch or the branch you pick. Last commits are shown for the first 200 entries of a folder. GitHub sends only the beginning of very large text files, and pictures over 5 MB and other binary files open on GitHub instead. Submodules open on GitHub, and links and images with relative addresses in a README aren't followed.

## Diffs

PRime colours code with a small tokenizer of its own (Swift, JavaScript and TypeScript, Python, Go, Rust, Ruby, Java, Kotlin, C, C++, Objective-C, C#, PHP, shell, JSON, YAML, TOML, HTML and XML, CSS and SQL). GitHub sends only the changed parts of a file, so a part that begins inside a block comment or multi-line string can be coloured wrongly until the next one. The first 300 files of a pull request are listed.

## Project layout

| Folder | Contents |
| --- | --- |
| `PRime/Models` | Data types |
| `PRime/Services` | GitHub GraphQL and REST client, Keychain, notifications, updates |
| `PRime/Store` | App state and demo data |
| `PRime/Views` | SwiftUI interface |
| `PRimeTests` | Unit tests |
| `Design` | Script that draws the app icon |
| `scripts` | Versioning and disk image build; `.github/workflows` builds published releases |

## License

[MIT](LICENSE)
