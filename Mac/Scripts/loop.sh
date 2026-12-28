#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/loop-java
jdk="$PWD/../.tools/jdk/bin"
if [[ "${1:---test}" == "--build" ]]; then
    xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -warnings-as-errors \
        -import-objc-header Sources/Quiet.h \
        Sources/{Peer,Direct,PhoneImage,PhoneBridge,Speech,Capture,Bailian,Delivery,Writing,KeyInput}.swift Tests/PhoneLoop.swift -o .build/PhoneLoop
    say -v Tingting -o .build/phone.wav --file-format=WAVE --data-format=LEI16@16000 '今天是星期三，我们一起去公园散步。'
    /usr/bin/python3 - <<'PY'
import wave, pathlib
tmp=pathlib.Path(".build/phone.wav")
with wave.open(str(tmp)) as f:
    assert f.getnchannels()==1 and f.getsampwidth()==2 and f.getframerate()==16000
    pathlib.Path(".build/phone.pcm").write_bytes(f.readframes(f.getnframes()))
tmp.unlink()
PY
else
    "$jdk/javac" -encoding UTF-8 --release 8 -d .build/loop-java ../Android/src/local/sbk/mobile/{Wire,Direct,Link,Phone,Capture}.java ../Android/tests/Loop.java
    "$jdk/java" -Djava.awt.headless=true -cp .build/loop-java local.sbk.mobile.Loop
fi
