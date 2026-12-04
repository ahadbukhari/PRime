#!/bin/bash
# Builds a Release copy of PRime and packs it into dist/PRime-<version>.dmg.
# The app is signed to run locally: no Apple developer account needed, but it is not notarized.
set -euo pipefail
cd "$(dirname "$0")/.."

# The release workflow passes the version from the tag; local builds use the project's.
version=${VERSION:-$(scripts/version.sh current)}
build=${BUILD:-$(scripts/version.sh build)}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "Building PRime $version (build $build)…"
xcodebuild -project PRime.xcodeproj -scheme PRime -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/derived" \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" CODE_SIGN_IDENTITY=- \
    -quiet build

app="$work/derived/Build/Products/Release/PRime.app"

# Re-sign with the hardened runtime and no entitlements, so no debugger or injected library can get in.
codesign --force --sign - --options runtime "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$work/image" dist
ditto "$app" "$work/image/PRime.app"
ln -s /Applications "$work/image/Applications"

dmg="dist/PRime-$version.dmg"
hdiutil create -volname "PRime $version" -srcfolder "$work/image" -fs HFS+ -format UDZO -ov -quiet "$dmg"
hdiutil verify -quiet "$dmg"

echo "Created $dmg"
echo "Open it and drag PRime onto Applications."
