#!/bin/bash
# 复用产品的请求、SSE 解码和事实守卫，不从钥匙串取值。
set -euo pipefail
umask 077
mac=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$mac/.build"
stage=$(mktemp -d "$mac/.build/blind.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -warnings-as-errors \
    -import-objc-header "$mac/Sources/Quiet.h" "$mac"/Sources/{Speech,Capture,Writing,KeyInput,Bailian}.swift \
    "$mac/Tests/Blind.swift" -o "$stage/blind"
"$stage/blind" "$@"
