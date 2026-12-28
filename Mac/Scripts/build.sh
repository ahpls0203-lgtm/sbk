#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build dist
stage=$(mktemp -d "$PWD/.build/stage.XXXXXXXX")
app="$stage/声笔.app"
out="$PWD/dist/声笔.app"
cleanup() {
    if [[ -d "$stage/previous.app" && ! -e "$out" ]]; then mv "$stage/previous.app" "$out"; fi
    rm -rf "$stage"
}
trap cleanup EXIT
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/VoicePen.iconset"
plutil -lint Info.plist
cp Info.plist "$app/Contents/"
cp ThirdPartyNotices.txt "$app/Contents/Resources/"
python3 Scripts/Tones.py "$app/Contents/Resources/Tones"
xcrun swift Scripts/Icon.swift "$stage/VoicePen.iconset"
iconutil -c icns "$stage/VoicePen.iconset" -o "$app/Contents/Resources/VoicePen.icns"
say -v Tingting -o "$app/Contents/Resources/demo.aiff" '今天是星期三，我们一起去公园散步。'
glass=LOCAL_GLASS
if [[ "${PUBLIC_GLASS:-0}" == 1 ]]; then glass=PUBLIC_GLASS; fi
plutil -insert VoicePenGlassMode -string "$glass" "$app/Contents/Info.plist"
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -warnings-as-errors \
    -import-objc-header Sources/Quiet.h \
    -D "$glass" Sources/*.swift Pointer/Trackpad.swift Tests/Check.swift -o "$app/Contents/MacOS/VoicePen"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose "$app"
if [[ -e "$out" ]]; then
    [[ ! -L "$out" && -f "$out/Contents/Info.plist" && "$(plutil -extract CFBundleIdentifier raw "$out/Contents/Info.plist")" == "local.sbk.VoicePen" ]] || exit 1
    mv "$out" "$stage/previous.app"
fi
mv "$app" "$out"
echo "$out"
