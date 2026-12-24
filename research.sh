#!/bin/bash
# Opt-in only. Each scenario uses billed requests and public HTTPS pages.
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    catalog|author|compare|stories|privacy) ;;
    *) echo 'Usage: ./research.sh catalog | author | compare | stories | privacy'; exit 2;;
esac
source ./env.sh
mkdir -p .build/research
export NSUnbufferedIO=YES
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/{Model,Desktop,Edge,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift Tests/Research.swift -o .build/research/Research
exec .build/research/Research "$1"
