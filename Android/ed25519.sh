#!/bin/bash
# 只裁出 Ed25519 验签 API，不导入整套加密提供程序或多版本资源。
set -euo pipefail
cd "$(dirname "$0")"
jdk=../.tools/jdk/bin
sdk=../.tools/sdk
bc=(../.tools/maven/org.bouncycastle/bcprov-jdk18on/1.81/*/bcprov-jdk18on-1.81.jar)
[[ ${#bc[@]} == 1 && "${1:?指定临时输出}" == /* && ! -e "$1" ]]
echo "249f396412b0c0ce67f25c8197da757b241b8be3ec4199386c00704a2457459b  ${bc[0]}" | shasum -a 256 -c -
"$jdk/java" -cp "${bc[0]}" org.bouncycastle.LICENSE | sed 's/ *$//' | cmp - assets/BouncyCastle-LICENSE.txt
"$jdk/java" -cp "$sdk/build-tools/35.0.0/lib/d8.jar" com.android.tools.r8.R8 \
    --release --classfile --no-data-resources --lib "$sdk/platforms/android-36/android.jar" \
    --pg-conf ed25519-rules.txt --output "$1" "${bc[0]}"
classes=$(unzip -Z1 "$1")
grep -Fxq 'org/bouncycastle/math/ec/rfc8032/Ed25519.class' <<< "$classes"
if grep -Ev '^org/bouncycastle/.*[.]class$' <<< "$classes" || grep -E '/(jcajce|jce)/' <<< "$classes"; then exit 1; fi
echo "PASS 离线验签子集 $(wc -l <<< "$classes" | tr -d ' ') 类，许可一致"
