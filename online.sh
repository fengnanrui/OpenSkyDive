#!/bin/bash
# Optional, live HTTPS integration using public trial sites. Never run in the default offline suite.
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    books|store) ;;
    *) echo 'Usage: ./online.sh books | store'; exit 2;;
esac
source ./env.sh
mkdir -p .build/online
export NSUnbufferedIO=YES
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{Model,Desktop,Edge,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift Tests/PublicDemo.swift -o .build/online/PublicDemo
exec .build/online/PublicDemo "$1"
