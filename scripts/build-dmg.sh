#!/bin/bash
# Builds a Release copy of PRime and packs it into dist/PRime-<version>.dmg.
# The app is signed to run locally: no Apple developer account needed, but it is not notarized.
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(scripts/version.sh current)
build=$(scripts/version.sh build)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "Building PRime $version (build $build)…"
xcodebuild -project PRime.xcodeproj -scheme PRime -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/derived" \
    CURRENT_PROJECT_VERSION="$build" CODE_SIGN_IDENTITY=- \
    -quiet build

app="$work/derived/Build/Products/Release/PRime.app"

# Xcode lets a debugger attach to locally signed builds. Re-sign without that, keeping the sandbox.
entitlements="$work/entitlements.plist"
codesign -d --entitlements - --xml "$app" > "$entitlements" 2>/dev/null
/usr/libexec/PlistBuddy -c 'Delete :com.apple.security.get-task-allow' "$entitlements"
codesign --force --sign - --entitlements "$entitlements" "$app"
codesign --verify --deep --strict "$app"
codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q com.apple.security.app-sandbox \
    || { echo "The packaged app lost its sandbox; not creating an image." >&2; exit 1; }

mkdir -p "$work/image" dist
ditto "$app" "$work/image/PRime.app"
ln -s /Applications "$work/image/Applications"

dmg="dist/PRime-$version.dmg"
hdiutil create -volname "PRime $version" -srcfolder "$work/image" -fs HFS+ -format UDZO -ov -quiet "$dmg"
hdiutil verify -quiet "$dmg"

echo "Created $dmg"
echo "Open it and drag PRime onto Applications."
