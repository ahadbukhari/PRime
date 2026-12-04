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
- **Review in the app**: description, conversation and diffs; comment, approve, request changes, close and reopen
- **Merge** with a merge commit, squash or rebase, limited to what the repository allows
- **Notification inbox**: grouped by repository, filtered by unread or reason; mark read or done, with alerts for new mentions and review requests
- **Repositories** with README, open pull requests, issues and workflow runs; create issues
- **Workflows (GitHub Actions)**: runs across your 20 most recently pushed repositories, jobs, steps and logs; re-run, cancel and manually dispatch
- **Projects**: kanban boards with drag and drop between statuses
- Menu bar item and notifications for new pull requests
- Follows the macOS light or dark theme, or pick one in Settings

## Requirements

- macOS 27.2 or later
- Xcode 27.2 or later

## Build and run

```bash
open PRime.xcodeproj
```

Then press ⌘R.

## Install

Build a disk image, open it and drag PRime onto Applications:

```bash
scripts/build-dmg.sh
```

The image is written to `dist/PRime-<version>.dmg`. The app is signed to run locally and is not notarized, so macOS will block a copy downloaded on another Mac until you allow it in System Settings → Privacy & Security. After installing a new build, macOS may ask once to let PRime use its saved Keychain token.

## Versioning

PRime uses [semantic versioning](https://semver.org). The version is `MARKETING_VERSION` in the Xcode project, the build number of a packaged app is the commit count, and both are shown in Settings. Changes are listed in the [changelog](CHANGELOG.md).

```bash
scripts/version.sh bump patch
```

Use `minor` or `major` for bigger releases, fill in the new changelog entry, commit, and tag that commit on `main` as `v<version>`.

## Connecting your account

PRime uses a [classic personal access token](https://github.com/settings/tokens/new?scopes=repo,read:org,project&description=PRime) with these scopes:

| Scope | Used for |
| --- | --- |
| `repo` | Repositories, pull requests, issues and workflows |
| `read:org` | Organization repositories and projects |
| `project` | Projects boards |

The token is stored in your macOS Keychain and is only sent to `api.github.com`.

## Demo mode

Debug builds can show sample data without a token: add `--demo` to the scheme's launch arguments.

## Project layout

| Folder | Contents |
| --- | --- |
| `PRime/Models` | Data types |
| `PRime/Services` | GitHub GraphQL and REST client, Keychain, notifications |
| `PRime/Store` | App state and demo data |
| `PRime/Views` | SwiftUI interface |
| `Design` | Script that draws the app icon |
| `scripts` | Versioning and disk image build |

## License

[MIT](LICENSE)
