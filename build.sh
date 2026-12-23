#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
app=".build/Tandem.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o .build/Tandem
swift Resources/Icon.swift
iconutil -c icns .build/Tandem.iconset -o "$app/Contents/Resources/Tandem.icns"
cp Resources/Info.plist "$app/Contents/"
mv .build/Tandem "$app/Contents/MacOS/"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
plutil -lint "$app/Contents/Info.plist"
echo "Built $app"
