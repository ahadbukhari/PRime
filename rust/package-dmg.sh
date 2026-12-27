#!/usr/bin/env bash
# Packs PRimeRust.app into dist/PRimeRust-<version>.dmg, which is what the app's updater downloads.
set -euo pipefail
cd "$(dirname "$0")"
./bundle.sh
version=${VERSION:-$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto target/PRimeRust.app "$work/PRimeRust.app"
ln -s /Applications "$work/Applications"
mkdir -p dist
dmg="dist/PRimeRust-$version.dmg"
# On CI runners hdiutil can fail while another process still holds the volume, so try a few times.
for attempt in 1 2 3 4 5; do
  hdiutil create -volname "PRimeRust $version" -srcfolder "$work" -fs HFS+ -format UDZO -ov "$dmg" && break
  [[ $attempt != 5 ]] || { echo "Could not create the disk image after $attempt attempts." >&2; exit 1; }
  sleep $((attempt * 5))
done
hdiutil verify -quiet "$dmg"
shasum -a 256 "$dmg"
