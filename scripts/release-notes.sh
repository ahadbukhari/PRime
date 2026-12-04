#!/bin/bash
# Prints the changelog for a release tag:
#
#   scripts/release-notes.sh v1.2.3
#
# It is the hand-written CHANGELOG.md entry for that version, if there is one, followed by
# the list of pull requests merged since the previous release, which GitHub generates.
set -euo pipefail
cd "$(dirname "$0")/.."

tag=${1:?usage: scripts/release-notes.sh v1.2.3}
version=${tag#v}
version=${version%%-*}

# The lines under "## <version>", without the empty bullet a fresh entry starts with.
entry=$(awk -v version="$version" '/^## / { found = ($2 == version); next } found && !/^- *$/' CHANGELOG.md)
if [[ -n ${entry//[[:space:]]/} ]]; then
    printf '## Highlights\n%s\n\n' "$entry"
fi

repository=${GH_REPO:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}
gh api "repos/$repository/releases/generate-notes" -f tag_name="$tag" --jq .body
