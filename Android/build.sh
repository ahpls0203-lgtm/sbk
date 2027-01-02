#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd .. && pwd)"
export JAVA_HOME="$root/.tools/jdk" ANDROID_HOME="$root/.tools/sdk"
export PATH="$JAVA_HOME/bin:$PATH"
tools="$ANDROID_HOME/build-tools/35.0.0"
platform="$ANDROID_HOME/platforms/android-36/android.jar"
scanner="$root/.tools/zxing-core.jar"
[[ "$(shasum -a 256 "$scanner" | cut -d' ' -f1)" == 8d8064c1636fdaef7189dd9055c7d59950a8940a12f2293956446ec3c109fd82 ]]
mkdir -p .build dist
stage=$(mktemp -d "$PWD/.build/compile.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
export TMPDIR="$stage" ANDROID_USER_HOME="$stage/preferences"
mkdir -p "$stage"/{classes,gen,dex}
./ed25519.sh "$stage/verify.jar"
cp -R assets "$stage/assets"
cp "$root/LICENSE" "$stage/assets/LICENSE.txt"
cp "$root/Mac/ThirdPartyNotices.txt" "$stage/assets/ThirdPartyNotices.txt"
python3 "$root/Remote/embed.py" "$stage/assets"
python3 "$root/Mac/Scripts/Tones.py" "$stage/assets/Tones"
# 保留五档浅深图标的原始 PNG，打包后仍可与定稿逐字节比对。
"$tools/aapt2" compile --no-crunch --dir res -o "$stage/resources.zip"
"$tools/aapt2" link -A "$stage/assets" -0 wav --manifest AndroidManifest.xml -I "$platform" -o "$stage/base.apk" \
    --java "$stage/gen" --min-sdk-version 31 --target-sdk-version 36 "$stage/resources.zip"
find src "$stage/gen" -name '*.java' -print > "$stage/source-list"
javac -encoding UTF-8 --release 8 -Xlint:all,-options,-deprecation -Werror -classpath "$platform:$scanner:$stage/verify.jar" \
    -d "$stage/classes" @"$stage/source-list"
jar cf "$stage/mobile.jar" -C "$stage/classes" .
"$tools/d8" --min-api 31 --release --lib "$platform" --output "$stage/dex" "$stage/mobile.jar" "$scanner" "$stage/verify.jar"
(cd "$stage/dex" && /usr/bin/zip -q -0 "$stage/base.apk" classes.dex)
"$tools/zipalign" -f 4 "$stage/base.apk" "$stage/aligned.apk"
private="$root/.private"
[[ ! -L "$private" ]] || exit 1
(umask 077; mkdir -p "$private")
store="$private/voicepen-android.p12"
secret="$private/voicepen-android.pass"
[[ -d "$private" && ! -L "$private" && ! -L "$store" && ! -L "$secret" ]] || exit 1
if [[ ! -e "$store" && ! -e "$secret" ]]; then
    (
        umask 077
        set -C
        /usr/bin/openssl rand -hex 32 > "$secret"
        keytool -genkeypair -alias voicepen -keystore "$store" -storetype PKCS12 \
          -storepass:file "$secret" -keypass:file "$secret" -keyalg RSA -keysize 3072 -validity 10000 \
          -dname "CN=VoicePen Android, O=SBK"
    )
fi
[[ -s "$store" && -s "$secret" ]] || { echo '签名材料不完整，停止且不覆盖'; exit 1; }
"$tools/apksigner" sign --ks "$store" --ks-key-alias voicepen --ks-pass "file:$secret" \
    --v4-signing-enabled false --out "$stage/voicepen.apk" "$stage/aligned.apk"
"$tools/apksigner" verify --verbose "$stage/voicepen.apk"
"$tools/zipalign" -c 4 "$stage/voicepen.apk"
mv "$stage/voicepen.apk" "dist/言漾.apk"
(cd dist && shasum -a 256 "言漾.apk" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
echo "$PWD/dist/言漾.apk"
