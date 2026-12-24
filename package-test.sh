#!/bin/bash
set -eu
cd "$(dirname "$0")"
source ./env.sh
mkdir -p .build/check
swiftc Tests/Fixture.swift -o .build/check/Lab
swiftc Tests/Packaged.swift -o .build/check/Packaged
if [[ ${1:-} == installed || ${1:-} == installed-launch || "${1:-}" == installed-search ]]; then
    # Exercise the installed process so TCC evaluates the actual signing identity.
    # Never start a second Tandem or quit the user's running copy.
    pid=$(pgrep -u "$(id -u)" -x Tandem)
    [[ "$pid" =~ ^[0-9]+$ ]] || { echo "Expected one installed Tandem"; exit 1; }
    if [[ "$1" == installed-search ]]; then
        exec .build/check/Packaged "$pid" 0 "$1"
    fi
    .build/check/Lab --short --background -ApplePersistenceIgnoreState YES &
    lab=$!
    trap 'kill "$lab" 2>/dev/null || true' EXIT
    sleep 1
    .build/check/Packaged "$pid" "$lab" "$1"
    exit 0
fi
if [[ ${1:-} == cross ]]; then
    mkdir -p .build/flows
    swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{Model,Desktop,Edge,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift Tests/{WorkApps,PackagedFlow}.swift -o .build/flows/packaged
    exec .build/flows/packaged
fi
.build/check/Lab &
lab=$!
.build/Tandem.app/Contents/MacOS/Tandem -ApplePersistenceIgnoreState YES >.build/check/app.log 2>&1 &
tandem=$!
trap 'kill "$tandem" "$lab" 2>/dev/null || true' EXIT
sleep 2
if [[ ${1:-} == web || ${1:-} == launch ]]; then
    .build/check/Packaged "$tandem" "$lab" "$1"
else
    .build/check/Packaged "$tandem" "$lab"
fi
