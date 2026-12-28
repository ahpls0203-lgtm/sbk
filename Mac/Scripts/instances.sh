#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -swift-version 5 -warnings-as-errors -parse-as-library Sources/Instance.swift Tests/InstanceProbe.swift -o .build/InstanceProbe
if [[ "${1:-}" == --build ]]; then exit 0; fi
/usr/bin/python3 Tests/Instances.py
