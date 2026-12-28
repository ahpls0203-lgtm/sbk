#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != "--existing" ]]; then Scripts/build.sh; fi
app="$PWD/dist/言漾 VoxRipple.app"
codesign --verify --strict --verbose "$app"
plutil -lint "$app/Contents/Info.plist"
[[ "$(plutil -extract LSUIElement raw "$app/Contents/Info.plist")" == true ]]
[[ -s "$app/Contents/Resources/VoicePen.icns" && -s "$app/Contents/Resources/demo.aiff" ]]
for icon in VoicePen.icns VoicePenDark.icns; do
    cmp "Resources/$icon" "$app/Contents/Resources/$icon"
done
cmp ThirdPartyNotices.txt "$app/Contents/Resources/ThirdPartyNotices.txt"
glass=$(plutil -extract VoicePenGlassMode raw "$app/Contents/Info.plist")
[[ "${PUBLIC_GLASS:-0}" != 1 || "$glass" == PUBLIC_GLASS ]]
if [[ "$glass" == PUBLIC_GLASS ]]; then
    if strings -a "$app/Contents/MacOS/VoicePen" | grep -E 'LensPanel|_hasActiveAppearance|_hasKeyAppearance|_hasMainAppearance' > /dev/null; then
        echo "公开构建仍含本地玻璃兼容方法" >&2
        exit 1
    fi
else
    [[ "$glass" == LOCAL_GLASS ]]
    strings -a "$app/Contents/MacOS/VoicePen" | grep -F '_hasActiveAppearanceIgnoringKeyFocus' > /dev/null
fi
echo "PASS 玻璃构建与许可 $glass"
if grep -En 'CGEventPost\(|pasteboardItems|NSPasteboard\.general\.string|kVK_Return|kVK_ANSI_V|\.post\(tap:' Sources/*.swift; then
    echo "发现向系统注键、读取通用剪贴板或模拟回车的路径" >&2
    exit 1
fi
# 触控板只放行鼠标与滚轮，快捷键仅可投向指定进程。
if grep -En 'CGEventPost\(|kVK_Return|NSPasteboard|keyboardSetUnicodeString|\.(post|postToPid)\(' Pointer/Trackpad.swift |
    grep -Ev '(event|scroll)\.post\(tap:\.cghidEventTap\)|(down|up)\.postToPid\(app.processIdentifier\)'; then exit 1; fi
Scripts/isolated.sh "$app" --check
Scripts/isolated.sh "$app" --preview
Scripts/instances.sh
for name in 录音 等待 设置 设置-深色; do
    [[ -s ".build/preview/$name.png" ]]
done
if cmp -s .build/preview/录音.png .build/preview/等待.png; then exit 1; fi
if cmp -s .build/preview/设置.png .build/preview/设置-深色.png; then exit 1; fi
echo "PASS 同版离线检查与控件导出"
