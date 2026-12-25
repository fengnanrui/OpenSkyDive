#!/bin/bash
# Local test fixtures only. The release APK never includes a generated voice.
set -euo pipefail
cd "$(dirname "$0")/.."
source ./env.sh
dir="$PWD/.build/talk-test"
mkdir -p "$dir"
umask 077
render(){
    say -v Tingting -r "$2" -o "$dir/$1.aiff" "$3"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$dir/$1.aiff" "$dir/$1.wav"
    python3 - "$dir/$1" <<'PY'
import sys,wave,pathlib
with wave.open(sys.argv[1]+'.wav','rb') as w:
    assert (w.getnchannels(),w.getframerate(),w.getsampwidth())==(1,16000,2)
    pathlib.Path(sys.argv[1]+'.pcm').write_bytes(w.readframes(w.getnframes()))
PY
}
render pause 170 暂停
render resume 170 继续
render stop 170 停止
render working 170 正在处理任务，请稍候
render paused 170 已暂停
render review 170 请核对这一步
render p 155 暂停
render r 184 继续
render s 162 停止
render other 170 确认发送
cd "$dir"
zip -q -j talk.zip pause.pcm resume.pcm stop.pcm working.pcm paused.pcm review.pcm
