#!/bin/bash
# 生产包只做静态读取。运行前复制、更换应用标识并重新签名，隔离用户偏好目录。
set -euo pipefail
cd "$(dirname "$0")/.."
sourceApp="$1"
mode="$2"
[[ "$mode" == --check || "$mode" == --preview || "$mode" == --unit ]] || exit 2
stage=$(mktemp -d "$PWD/.build/isolated.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/VoicePenCheck.app"
id="local.sbk.offline.$(uuidgen)"
ditto "$sourceApp" "$app"
plist="$app/Contents/Info.plist"
[[ ! -L "$plist" && ! -L "$app/Contents/MacOS/VoicePen" ]]
if [[ "$mode" == --unit ]]; then
    glass=$(plutil -extract VoicePenGlassMode raw "$plist")
    xcrun swiftc -swift-version 5 -O -whole-module-optimization -target arm64-apple-macos26.0 -parse-as-library -warnings-as-errors \
        -import-objc-header Sources/Quiet.h -D "$glass" -D CORE_TESTS \
        Sources/*.swift Pointer/Trackpad.swift Tests/Check.swift Tests/PolishCases.swift -o "$app/Contents/MacOS/VoicePen"
    mode=--check
fi
plutil -replace CFBundleIdentifier -string "$id" "$plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$id" ]]
codesign -dv "$app" 2>&1 | grep -Fx "Identifier=$id" > /dev/null
export HOME="$stage/home" CFFIXED_USER_HOME="$stage/home" TMPDIR="$stage/tmp/"
mkdir -p "$HOME/Library/Preferences" "$TMPDIR"
(cd "$stage" && "$app/Contents/MacOS/VoicePen" "$mode")
if [[ "$mode" == --preview ]]; then
    for name in 录音 等待 设置 设置-深色; do [[ -s "$stage/preview/$name.png" ]]; done
    mkdir -p .build/preview
    ditto "$stage/preview" .build/preview
fi
