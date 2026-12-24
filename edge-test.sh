#!/bin/bash
# Explicit, billed online trial using a disposable browser profile.
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
case "${1:-}" in
    grid|pages) url=https://datatables.net/examples/core/basic_init/zero_configuration.html ;;
    tabs|safety) url=https://www.w3.org/WAI/ARIA/apg/patterns/tabs/examples/tabs-automatic/ ;;
    shop) url=https://www.saucedemo.com/ ;;
    mdn) url=https://developer.mozilla.org/en-US/docs/Web/CSS/Reference/Properties/color ;;
    chart) url=https://www.chartjs.org/docs/latest/samples/bar/vertical.html ;;
    *) echo 'Usage: ./edge-test.sh grid | pages | tabs | shop | safety | mdn | chart'; exit 2 ;;
esac
mkdir -p .build/v7
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{ScreenInk,Model,Desktop,Edge,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift Tests/EdgeRun.swift -o .build/v7/EdgeRun
profile="$(mktemp -d "$PWD/.build/v7/edge-XXXXXXXX")"
"/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge" --user-data-dir="$profile" --no-first-run --no-default-browser-check --disable-sync --disable-background-networking "$url" >"$profile/launch.log" 2>&1 &
pid=$!
cleanupTrial() {
    if ps -p "$pid" -o command= | grep -Fq -- "--user-data-dir=$profile "; then
        kill -TERM "$pid"
        wait "$pid" || true
    fi
    if ! kill -0 "$pid" 2>/dev/null; then rm -rf "$profile"; fi
}
trap cleanupTrial EXIT
sleep 5
NSUnbufferedIO=YES .build/v7/EdgeRun "$1" "$pid" "$profile"
