#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
jdk="$PWD/../.tools/jdk/bin"
src=src/local/sbk/mobile
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/check.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
"$jdk/javac" --release 8 -encoding UTF-8 -Xlint:all,-options -Werror -d "$stage" \
    "$src"/{Link,Capture,Phone,Motion}.java tests/PhoneChecks.java
"$jdk/java" -cp "$stage" local.sbk.mobile.PhoneChecks
[[ "$(grep -h -F '.getPrimaryClip()' "$src"/*.java | wc -l | tr -d ' ')" == 1 ]]
[[ "$(grep -c 'android.permission.INTERNET' AndroidManifest.xml)" == 1 ]]
grep -q 'android:usesCleartextTraffic="false"' AndroidManifest.xml
grep -q 'android:allowBackup="false"' AndroidManifest.xml
grep -q 'TLSv1.3' "$src/Wire.java"
grep -q 'MessageDigest.isEqual(pin' "$src/Wire.java"
if grep -E 'new (Socket|URL)\(|HttpURLConnection|WebView|[.]getByName\(' "$src"/*.java; then exit 1; fi
if grep -E 'BIND_INPUT_METHOD|READ_MEDIA|READ_EXTERNAL_STORAGE' AndroidManifest.xml; then exit 1; fi
[[ "$(grep -h -F '.openInputStream(' "$src"/*.java | wc -l | tr -d ' ')" == 1 ]]
[[ "$(grep -h -F '.openAssetFileDescriptor(' "$src"/*.java | wc -l | tr -d ' ')" == 1 ]]
grep -q 'Intent.EXTRA_LOCAL_ONLY,true' "$src/MainActivity.java"
grep -q 'openAssetFileDescriptor(uri,"r")' "$src/MainActivity.java"
if grep -E 'getPrimaryClip|coerceToText|openInputStream' "$src"/{Bubble,Direct,Home,Phone}.java; then exit 1; fi
if grep -E 'AudioRecord|[.]record[(]|ClipboardManager|[.]startRecording[(]' "$src/Bubble.java"; then exit 1; fi
./build.sh
python3 - <<'PY'
from zipfile import ZipFile, ZIP_STORED
from pathlib import Path
with ZipFile("dist/言漾.apk") as apk:
    assert apk.read("assets/LICENSE.txt")==Path("../LICENSE").read_bytes()
    assert apk.read("assets/ThirdPartyNotices.txt")==Path("../Mac/ThirdPartyNotices.txt").read_bytes()
    for name in ("BouncyCastle","ZXing"):
        license="assets/"+name+"-LICENSE.txt"
        assert apk.read(license)==Path(license).read_bytes()
    dex=apk.read("classes.dex")
    assert b'Lorg/bouncycastle/math/ec/rfc8032/Ed25519;' in dex and b'Lorg/bouncycastle/jce/provider/' not in dex
    assert not any(n.endswith((".vrsites","station.pub","signing.key")) for n in apk.namelist())
    for name in ("start","local","verified","copied","check","failed","network","cancel"):
        audio=apk.getinfo("assets/Tones/"+name+".wav")
        assert audio.compress_type==ZIP_STORED and apk.read(audio).startswith(b"RIFF")
    assert not any(".private" in name or name.endswith((".p12",".pass",".pem")) for name in apk.namelist())
PY
tools=../.tools/sdk/build-tools/35.0.0
badge=$("$tools/aapt" dump badging "dist/言漾.apk")
grep -Fx "application-label:'言漾'" <<< "$badge"
echo "$badge" | grep -E '^package:|^sdkVersion:|^targetSdkVersion:|^launchable-activity:'
(cd dist && shasum -a 256 -c SHA256SUMS)
