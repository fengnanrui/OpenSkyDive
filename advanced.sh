#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh
export NSUnbufferedIO=YES
mkdir -p .build/v3
case "${1:-web}" in
reading) swiftc -swift-version 5 -parse-as-library Tests/ReadingRun.swift -o .build/v3/ReadingRun; exec .build/v3/ReadingRun;;
web) name=WebRun;;
long) name=LongRun;;
hour) name=HourRun;;
portal) name=PortalRun;;
site) name=SiteRun;;
talk|duplex|duplex-zh|voice-input|handsfree|launcher)
    if [[ $1 == launcher ]]; then
        name=LauncherRun
    elif [[ $1 == voice-input ]]; then
        mkdir -p .build/voice-input
        say -o .build/voice-input/request.aiff -v Tingting -r 135 "打开计算器"
        say -o .build/voice-input/clear.aiff -v Tingting -r 135 "清除标注"
        say -o .build/voice-input/stop.aiff -v Tingting -r 140 "停止"
        name=VoiceInputRun
    elif [[ $1 == handsfree ]]; then
        mkdir -p .build/bar
        say -o .build/bar/request.aiff -v Tingting -r 135 "打开计算器"
        say -o .build/bar/stop.aiff -v Tingting -r 140 "停止"
        say -o .build/bar/question.aiff -v Samantha -r 145 "What is the value of the title field in this window?"
        swiftc Tests/Fixture.swift -o .build/bar/Lab
        name=HandsFreeRun
    elif [[ $1 == duplex-zh ]]; then
        mkdir -p .build/v5/zh
        say -o .build/v5/zh/correction.aiff -v Tingting -r 160 "把地区改成东部，不要选西部。"
        say -o .build/v5/zh/stop.aiff -v Tingting -r 150 "停止。"
        name=DuplexRun
    elif [[ $1 == duplex ]]; then
        mkdir -p .build/v4
        say -o .build/v4/correction.aiff -v Samantha -r 140 "Choose east instead of west."
        say -o .build/v4/stop.aiff -v Samantha -r 140 "Stop."
        name=DuplexRun
    else
        say -o .build/v3/east.aiff -v Samantha -r 140 "Choose east instead of west."
        name=ConversationTest
    fi
    files=()
    for f in Sources/*.swift; do
        if [[ $f != Sources/App.swift ]]; then files+=("$f"); fi
    done
    swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" "${files[@]}" "Tests/$name.swift" -o ".build/v3/$name"
    if [[ $1 == duplex-zh ]]; then exec ".build/v3/$name" zh; fi
    exec ".build/v3/$name";;
drop|cross) name=DropRun;;
*) exit 2;;
esac
flags=(-swift-version 5)
if [[ $name == PortalRun ]]; then flags+=(-D OPENSKYDIVE_FIXTURE); fi
swiftc "${flags[@]}" -target "$(uname -m)-apple-macos14.0" Sources/{Model,Desktop,Edge,Session,Policy,Local,WindowVision,Runtime,Navigation,Pointer,WebDesk,Drop}.swift "Tests/$name.swift" -o ".build/v3/$name"
if [[ $name == PortalRun ]]; then
    file="$(mktemp .build/v3/portal.XXXXXX)"
    python3 Tests/Portal.py "$file" &
    server=$!
    trap 'kill "$server" 2>/dev/null || true' EXIT
    for i in {1..100}; do [[ -s $file ]] && break; sleep .05; done
    .build/v3/PortalRun "$file"
elif [[ $name == DropRun ]]; then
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
