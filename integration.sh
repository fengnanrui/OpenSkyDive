#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
mkdir -p .build/check
files=()
for f in Sources/*.swift; do
    if [[ $f != Sources/App.swift ]]; then files+=("$f"); fi
done
compile() {
    swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" "${files[@]}" "Tests/$1.swift" -o ".build/check/$1"
}
if [[ ${1:-all} == 1 || ${1:-all} == all ]]; then
    compile Interrupt
    rm -f .build/check/port
    python3 Tests/HTTP.py &
    server=$!
    trap 'kill "$server" 2>/dev/null || true' EXIT
    for i in {1..100}; do [[ -s .build/check/port ]] && break; sleep .05; done
    .build/check/Interrupt "$(cat .build/check/port)"
    kill "$server"
    wait "$server" 2>/dev/null || true
    trap - EXIT
    compile Click
    .build/check/Click
    .build/check/Click share
fi
if [[ ${1:-all} == 2 || ${1:-all} == all ]]; then
    swiftc Tests/Fixture.swift -o .build/check/Lab
    compile Native
    .build/check/Lab &
    lab=$!
    trap 'kill "$lab" 2>/dev/null || true' EXIT
    sleep 1
    .build/check/Native "$lab"
    kill "$lab"
    wait "$lab" 2>/dev/null || true
    trap - EXIT
fi
if [[ ${1:-all} == 3 || ${1:-all} == all ]]; then
    say -o .build/check/speech.aiff -v Samantha -r 145 "Rename Saturday adventures"
    compile CompanionTest
    swiftc Tests/Fixture.swift -o .build/check/Lab
    .build/check/Lab &
    lab=$!
    trap 'kill "$lab" 2>/dev/null || true' EXIT
    sleep 1
    .build/check/CompanionTest "$lab"
fi
