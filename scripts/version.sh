#!/bin/bash
# The app version lives in one place: MARKETING_VERSION in the Xcode project.
#
#   scripts/version.sh                      print the version and build number
#   scripts/version.sh bump patch           1.2.3 -> 1.2.4 (also: minor, major)
#   scripts/version.sh set 2.0.0            set an exact version
#
# The build number is the number of commits, so it rises on its own.
set -euo pipefail
cd "$(dirname "$0")/.."

project=PRime.xcodeproj/project.xcproj
changelog=CHANGELOG.md

current() { sed -nE 's/.*"MARKETING_VERSION": "([^"]+)".*/\1/p' "$project" | head -1; }
build() { git rev-list --count HEAD; }

apply() {
    local new=$1 old
    old=$(current)
    [[ $new =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.3" >&2; exit 1; }
    [[ $new != "$old" ]] || { echo "Already at $new" >&2; exit 1; }
    sed -i '' -E "s/(\"MARKETING_VERSION\": )\"[^\"]+\"/\1\"$new\"/" "$project"
    # Open a changelog entry above the newest one.
    awk -v heading="## $new - $(date -u +%Y-%m-%d)" \
        '!done && /^## / { print heading "\n\n- \n"; done = 1 } { print }' "$changelog" > "$changelog.tmp"
    mv "$changelog.tmp" "$changelog"
    echo "$old -> $new. Describe the changes in $changelog and commit; merging into main publishes the release."
}

case ${1:-} in
    "") echo "$(current) (build $(build))" ;;
    current) current ;;
    build) build ;;
    set) apply "${2:?usage: scripts/version.sh set 1.2.3}" ;;
    bump)
        IFS=. read -r major minor patch <<< "$(current)"
        case ${2:-} in
            major) apply "$((major + 1)).0.0" ;;
            minor) apply "$major.$((minor + 1)).0" ;;
            patch) apply "$major.$minor.$((${patch:-0} + 1))" ;;
            *) echo "usage: scripts/version.sh bump major|minor|patch" >&2; exit 1 ;;
        esac ;;
    *) echo "usage: scripts/version.sh [current|build|bump <part>|set <version>]" >&2; exit 1 ;;
esac
