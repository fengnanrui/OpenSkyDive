#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
export NSUnbufferedIO=YES
mkdir -p .build/v3
case "${1:-web}" in
web) name=WebRun;;
site) name=SiteRun;;
talk)
    say -o .build/v3/east.aiff -v Samantha -r 140 "Choose east instead of west."
    files=()
    for f in Sources/*.swift; do
        if [[ $f != Sources/App.swift ]]; then files+=("$f"); fi
    done
    swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" "${files[@]}" Tests/ConversationTest.swift -o .build/v3/Talk
    exec .build/v3/Talk;;
drop|cross) name=DropRun;;
*) exit 2;;
esac
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{Model,Desktop,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift "Tests/$name.swift" -o ".build/v3/$name"
if [[ $name == DropRun ]]; then
    swiftc Tests/DropApp.swift -o .build/v3/DropApp
    if [[ $1 == cross ]]; then
        .build/v3/DropApp receiver -ApplePersistenceIgnoreState YES &
        dst=$!
        sleep 1
        .build/v3/DropApp sender -ApplePersistenceIgnoreState YES &
        src=$!
    else
        .build/v3/DropApp -ApplePersistenceIgnoreState YES &
        src=$!
        dst=$src
    fi
    trap 'kill "$src" "$dst" 2>/dev/null || true' EXIT
    sleep 2
    ".build/v3/$name" "$src" "$dst"
else
    ".build/v3/$name"
fi
