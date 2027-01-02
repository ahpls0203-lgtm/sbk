#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/test.sh "$@"
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
Scripts/install.sh "$stage/独立试用"
mkdir "$stage/独立试用/许可"
cp ../LICENSE "$stage/独立试用/许可/LICENSE"
cmp ../LICENSE "$stage/独立试用/言漾.app/Contents/Resources/LICENSE"
glass=$(plutil -extract VoicePenGlassMode raw "$stage/独立试用/言漾.app/Contents/Info.plist")
{
    if [[ "$glass" == PUBLIC_GLASS ]]; then
        echo "纯公开回退版 · 悬浮窗使用系统公开接口，非激活时折射可能减弱。"
    else
        echo "本地折射版 · 仅悬浮窗使用非公开绘制外观方法。系统更新后若显示异常，可换纯公开回退版。"
    fi
    echo "两版共用应用标识，请保存暂存稿并退出正在运行的版本后再切换。"
    echo
    cat 试用说明.txt
} > "$stage/独立试用/试用说明.txt"
# 显式带上 UTF-8 文件名标记，保留可执行位，避免不同解压器把中文当作旧编码。
/usr/bin/python3 - "$stage" <<'PY'
import sys, zipfile
from pathlib import Path

stage = Path(sys.argv[1])
root = stage / "独立试用"
archive = stage / "言漾-Mac.zip"
with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as z:
    for path in sorted(root.rglob("*")):
        # 以中文目录收纳外层许可，所有归档项继续强制 UTF-8 标志。
        z.write(path, path.relative_to(root))
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    assert z.read("许可/LICENSE")==z.read("言漾.app/Contents/Resources/LICENSE")==Path("../LICENSE").read_bytes()
    assert "试用说明.txt" in z.namelist()
    assert z.getinfo("言漾.app/Contents/MacOS/VoicePen").external_attr >> 16 & 0o111
    assert all(i.flag_bits & 0x800 for i in z.infolist())
PY
ditto -x -k "$stage/言漾-Mac.zip" "$stage/解包核验"
app="$stage/解包核验/言漾.app"
codesign --verify --strict --verbose "$app"
diff -qr "$stage/独立试用" "$stage/解包核验"
Scripts/isolated.sh "$app" --check
mv "$stage/言漾-Mac.zip" dist/
(cd dist && shasum -a 256 "言漾-Mac.zip" "言漾.app/Contents/MacOS/VoicePen" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
echo "PASS 脱离仓库独立解包、签名、内容逐字节与短句读回"
