#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sourceApp="$PWD/dist/言漾 VoxRipple.app"
destination="${1:-$HOME/Applications}"
target="$destination/言漾 VoxRipple.app"
if [[ -e "$target" || -L "$target" ]]; then
    echo "目标已有同名应用，保留原样，请另选目录。" >&2
    exit 1
fi
codesign --verify --strict "$sourceApp"
mkdir -p "$destination"
ditto "$sourceApp" "$target"
codesign --verify --strict "$target"
diff -qr "$sourceApp" "$target"
echo "安装完成，未自动启动 $target"
