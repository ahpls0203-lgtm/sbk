#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/target.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
export CFFIXED_USER_HOME="$stage" HOME="$stage" TMPDIR="$stage/"
xcrun swiftc -swift-version 5 -parse-as-library -warnings-as-errors Tests/RewriteTarget.swift -o "$stage/Target"
cat Sources/Delivery.swift Tests/RewriteProbe.swift > "$stage/main.swift"
xcrun swift -swift-version 5 "$stage/main.swift" "$stage/Target"
