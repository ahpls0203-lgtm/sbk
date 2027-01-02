#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
python3 prepare.py --check
mkdir -p dist
# 白名单打包，无部署目录、二进制、身份或本地配置。
python3 - <<'PY'
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
target = Path('dist/言漾-远程自管.zip')
allowed = ['LICENSE','README.md','prepare.py','relay.py','deploy.py','health.py','sites.py','Sign.swift','embed.py','check.py']
def source(name):
    return Path('../LICENSE') if name=='LICENSE' else Path(name)
with ZipFile(target,'w') as bundle:
    for name in allowed:
        path = source(name)
        assert not path.is_symlink() and path.is_file()
        info = ZipInfo(name)
        info.external_attr = (0o100755 if name.endswith('.py') else 0o100644) << 16
        bundle.writestr(info,path.read_bytes(),compress_type=ZIP_DEFLATED)
with ZipFile(target) as bundle:
    assert bundle.namelist() == allowed and bundle.testzip() is None
    assert all(bundle.read(name)==source(name).read_bytes() for name in allowed)
PY
(cd dist && shasum -a 256 "言漾-远程自管.zip" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
