#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
if [[ "${1:-}" == "--preview" ]]; then
    sources=()
    for file in Sources/*.swift; do
        if [[ "$file" != "Sources/App.swift" ]]; then sources+=("$file"); fi
    done
    swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" "${sources[@]}" Tests/Preview.swift -o .build/preview
    .build/preview
else
    swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{Model,Credentials,Desktop,Edge,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift Tests/Tests.swift -o .build/tests
    .build/tests "$@"
fi
