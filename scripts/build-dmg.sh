#!/bin/bash
# Builds a Release copy of PRime and packs it into dist/PRime-<version>.dmg.
# By default the app is signed to run locally: no Apple developer account needed, but it is not notarized.
# Set SIGN_IDENTITY to a "Developer ID Application" identity to sign with it, and also
# NOTARY_KEY (path to an App Store Connect API key), NOTARY_KEY_ID and NOTARY_ISSUER_ID to notarize.
set -euo pipefail
cd "$(dirname "$0")/.."

# The release workflow passes the version from the tag; local builds use the project's.
version=${VERSION:-$(scripts/version.sh current)}
build=${BUILD:-$(scripts/version.sh build)}
identity=${SIGN_IDENTITY:--}
# Apple's timestamp keeps a Developer ID signature valid after the certificate expires.
timestamp=--timestamp
[[ $identity != - ]] || timestamp=--timestamp=none
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "Building PRime $version (build $build)…"
xcodebuild -project PRime.xcodeproj -scheme PRime -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/derived" \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" CODE_SIGN_IDENTITY=- \
    -quiet build

app="$work/derived/Build/Products/Release/PRime.app"

# Re-sign with the hardened runtime and no entitlements, so no debugger or injected library can get in.
codesign --force --sign "$identity" --options runtime "$timestamp" "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$work/image" dist
ditto "$app" "$work/image/PRime.app"
ln -s /Applications "$work/image/Applications"

dmg="dist/PRime-$version.dmg"
# On CI runners hdiutil can fail while another process still holds the volume, so try a few times.
for attempt in 1 2 3 4 5; do
    hdiutil create -volname "PRime $version" -srcfolder "$work/image" -fs HFS+ -format UDZO -ov "$dmg" && break
    [[ $attempt != 5 ]] || { echo "Could not create the disk image after $attempt attempts." >&2; exit 1; }
    echo "Disk image attempt $attempt failed; retrying…" >&2
    sleep $((attempt * 5))
done
hdiutil verify -quiet "$dmg" || { echo "The disk image did not pass verification." >&2; exit 1; }

if [[ $identity != - ]]; then
    codesign --force --sign "$identity" --timestamp "$dmg"
    if [[ -n ${NOTARY_KEY:-} && -n ${NOTARY_KEY_ID:-} && -n ${NOTARY_ISSUER_ID:-} ]]; then
        echo "Notarizing…"
        xcrun notarytool submit "$dmg" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
            --issuer "$NOTARY_ISSUER_ID" --wait --timeout 30m
        # Fails if Apple rejected the image, which stops the release.
        xcrun stapler staple "$dmg"
    else
        echo "Signed, but not notarized: the NOTARY_ variables are not all set." >&2
    fi
fi

echo "Created $dmg"
echo "Open it and drag PRime onto Applications."
