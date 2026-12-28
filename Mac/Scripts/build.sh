#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build dist
stage=$(mktemp -d "$PWD/.build/stage.XXXXXXXX")
app="$stage/言漾 VoxRipple.app"
out="$PWD/dist/言漾 VoxRipple.app"
cleanup() {
    if [[ -d "$stage/previous.app" && ! -e "$out" ]]; then mv "$stage/previous.app" "$out"; fi
    rm -rf "$stage"
}
trap cleanup EXIT
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
plutil -lint Info.plist
cp Info.plist "$app/Contents/"
cp ThirdPartyNotices.txt "$app/Contents/Resources/"
python3 ../Remote/embed.py "$app/Contents/Resources"
python3 Scripts/Tones.py --mac "$app/Contents/Resources/Tones"
# 访达使用浅色原件，设置窗口按自身外观选图。不在打包时重绘。
cp -X Resources/VoicePen.icns Resources/VoicePenDark.icns "$app/Contents/Resources/"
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
