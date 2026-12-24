#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
app="$PWD/.build/pilot/CanvasTrial.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>CanvasTrial</string>
<key>CFBundleIdentifier</key><string>local.openskydive.canvastrial</string>
<key>CFBundleExecutable</key><string>CanvasTrial</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
swiftc -swift-version 5 Tests/CanvasApp.swift -o "$app/Contents/MacOS/CanvasTrial"
codesign --force --sign - --timestamp=none "$app"
if [[ ${1:-} == package ]]; then
    swiftc Tests/Packaged.swift -o .build/pilot/Packaged
    "$app/Contents/MacOS/CanvasTrial" -ApplePersistenceIgnoreState YES &
    board=$!
    sleep 1
    .build/OpenSkyDive.app/Contents/MacOS/OpenSkyDive -ApplePersistenceIgnoreState YES >.build/pilot/packaged-app.log 2>&1 &
    openskydive=$!
    trap 'kill "$openskydive" "$board" 2>/dev/null || true' EXIT
    sleep 2
    .build/pilot/Packaged "$openskydive" "$board" pointer
    exit 0
fi
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{Model,Desktop,Edge,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift Tests/Pilot.swift -o .build/pilot/verify
.build/pilot/verify "$app" "$@"
