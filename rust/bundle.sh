#!/usr/bin/env bash
# Builds "PRimeRust.app" for both Apple silicon and Intel.
#   VERSION, BUILD    the release's numbers; otherwise Cargo.toml's and the commit count
#   SIGN_IDENTITY     a "Developer ID Application" identity; otherwise signed to run locally
set -euo pipefail
cd "$(dirname "$0")"
version=${VERSION:-$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)}
build=${BUILD:-$(git rev-list --count HEAD)}
identity=${SIGN_IDENTITY:--}
export MACOSX_DEPLOYMENT_TARGET=13.0
parts=()
for target in aarch64-apple-darwin x86_64-apple-darwin; do
  PRIME_VERSION="$version" PRIME_BUILD="$build" cargo build --release --target "$target"
  parts+=("target/$target/release/primerust")
done
app="target/PRimeRust.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${parts[@]}" -output "$app/Contents/MacOS/PRimeRust"
cp assets/PRimeRust.icns "$app/Contents/Resources/"
cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>PRimeRust</string>
  <key>CFBundleIdentifier</key><string>io.github.ahadbukhari.PRimeRust</string>
  <key>CFBundleName</key><string>PRimeRust</string>
  <key>CFBundleIconFile</key><string>PRimeRust.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>$MACOSX_DEPLOYMENT_TARGET</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# The hardened runtime and no entitlements, so no debugger or injected library can get in.
timestamp=--timestamp
[[ $identity != - ]] || timestamp=--timestamp=none
codesign --force --sign "$identity" --options runtime "$timestamp" "$app"
codesign --verify --deep --strict "$app"
echo "Built: $PWD/$app (version $version, build $build)"
