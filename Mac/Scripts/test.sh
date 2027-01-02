#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != "--existing" ]]; then Scripts/build.sh; fi
app="$PWD/dist/言漾.app"
codesign --verify --strict --verbose "$app"
plutil -lint "$app/Contents/Info.plist"
for key in CFBundleName CFBundleDisplayName; do
    [[ "$(plutil -extract "$key" raw "$app/Contents/Info.plist")" == 言漾 ]]
done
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
if grep -En 'CGEventPost\(|NSPasteboard\.general\.string|kVK_Return|\.post\(tap:' Sources/*.swift; then
    echo "发现向系统注键、读取通用剪贴板或模拟回车的路径" >&2
    exit 1
fi
# 读取多类型快照和定向粘贴只能存在于投递实现中。
[[ "$(grep -h -c 'pasteboardItems' Sources/Delivery.swift)" == 1 ]]
[[ "$(grep -h -c 'kVK_ANSI_V' Sources/Delivery.swift)" == 2 ]]
[[ "$(grep -h -c 'kVK_ANSI_C' Sources/Delivery.swift)" == 2 ]]
if grep -En 'pasteboardItems|kVK_ANSI_[CV]|[.]postToPid[(]' Sources/*.swift | grep -v '^Sources/Delivery.swift:'; then exit 1; fi
# 触控板只放行鼠标与滚轮，快捷键仅可投向指定进程。
if grep -En 'CGEventPost\(|kVK_Return|NSPasteboard|keyboardSetUnicodeString|\.(post|postToPid)\(' Pointer/Trackpad.swift |
    grep -Ev '(event|scroll)\.post\(tap:\.cghidEventTap\)|(down|up)\.postToPid\(app.processIdentifier\)'; then exit 1; fi
if strings -a "$app/Contents/MacOS/VoicePen" | grep -E 'Check[.]swift|KeyProbe|首用菜单与默认隔离' >/dev/null ||
    nm "$app/Contents/MacOS/VoicePen" | xcrun swift-demangle | grep -E 'VoicePen[.]Check[.]' >/dev/null; then
    echo '发行包混入测试实现' >&2
    exit 1
fi
Scripts/isolated.sh "$app" --check
Scripts/isolated.sh "$app" --unit
Scripts/isolated.sh "$app" --preview
Scripts/instances.sh
for name in 录音 等待 设置 设置-深色; do
    [[ -s ".build/preview/$name.png" ]]
done
if cmp -s .build/preview/录音.png .build/preview/等待.png; then exit 1; fi
if cmp -s .build/preview/设置.png .build/preview/设置-深色.png; then exit 1; fi
echo "PASS 同版离线检查与控件导出"
