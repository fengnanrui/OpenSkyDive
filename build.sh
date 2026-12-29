#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
identity="${OPENSKYDIVE_SIGNING_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    # Include local untrusted identities. Never grant system trust or fall back
    # to an ad-hoc signature when the usual key is unavailable.
    identity="$(security find-identity -p codesigning | awk '/"Tandem Local Code Signing"/ {print $2}' | sort -u)"
fi
if [[ "$identity" != "-" && ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo 'No unique signing identity. Set OPENSKYDIVE_SIGNING_IDENTITY to the certificate fingerprint, or use - only for a disposable build.' >&2
    exit 1
fi
stage="$(mktemp -d .build/tmp/openskydive-build.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/OpenSkyDive.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$app/Contents/MacOS/OpenSkyDive"
swift Resources/Icon.swift
iconutil -c icns .build/OpenSkyDive.iconset -o "$app/Contents/Resources/OpenSkyDive.icns"
cp Resources/Info.plist "$app/Contents/"
cp Ports/shared/{reader.txt,inspect.txt,pick.txt,unsafe-pick.txt,region.js,read.js,route.txt,restricted.txt,finder.txt,search.js} "$app/Contents/Resources/"
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --strict "$app"
if [[ "$identity" != "-" ]]; then
    codesign --verify -R="identifier \"local.tandem.mac\" and certificate leaf = H\"$identity\"" "$app"
fi
codesign -dr - "$app"
plutil -lint "$app/Contents/Info.plist"
# Leave the previous bundle untouched if signing is cancelled or fails.
dest=".build/OpenSkyDive.app"
if [[ -e "$dest" ]]; then mv "$dest" "$stage/previous.app"; fi
if ! mv "$app" "$dest"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$dest"; fi
    exit 1
fi
echo "Built $dest"
