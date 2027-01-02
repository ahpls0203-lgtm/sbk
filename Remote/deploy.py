#!/usr/bin/env python3
"""只对指定的新 Debian 主机部署，默认本地预演。沿用仓内会合站加固模板。"""
import argparse
import hashlib
import ipaddress
import os
from pathlib import Path
import re

import ssl
import subprocess
import tempfile
from relay import read_permits
from embed import install

ROOT = Path(__file__).resolve().parent
BASE = """#!/bin/bash
set -euo pipefail
umask 077
test "$(id -u)" = 0
home=/etc/voxripple
unit=/etc/systemd/system/voxripple.service
"""

def setup(host):
    ip = ipaddress.IPv4Address(host)
    if not ip.is_global or ip.is_multicast:
        raise ValueError("请使用新站点的固定公网 IPv4")
    src = (ROOT/'relay.py').read_bytes()
    checksum = hashlib.sha256(src).hexdigest()
    if b'\nVOXRIPPLE_SOURCE\n' in src:
        raise ValueError("源码分隔符冲突")
    return BASE + f"""test ! -e "$home" && test ! -e "$unit" || exit 2
python3 -I -B -c 'import ssl,sys; assert sys.version_info >= (3,11) and ssl.HAS_TLSv1_3'
command -v openssl >/dev/null
install -d -m 700 "$home"
cd "$home"
cat > relay.py <<'VOXRIPPLE_SOURCE'
{src.decode().rstrip()}
VOXRIPPLE_SOURCE
echo '{checksum}  relay.py' | sha256sum --check
python3 -I -B relay.py --help >/dev/null
openssl req -new -newkey rsa:2048 -noenc -x509 -days 365 -sha256 \
  -subj '/CN=VoxRipple' -addext 'subjectAltName=IP:{ip}' -addext 'extendedKeyUsage=serverAuth' \
  -addext 'basicConstraints=critical,CA:FALSE' -addext 'keyUsage=critical,digitalSignature,keyEncipherment' \
  -keyout tls.key -out tls.pem 2>/dev/null
cat > "$unit" <<'SERVICE'
[Unit]
Description=VoxRipple paired voice
After=network.target
ConditionPathExists=/etc/voxripple/allowed

[Service]
Type=exec
DynamicUser=yes
LoadCredential=relay.py:/etc/voxripple/relay.py
LoadCredential=tls.pem:/etc/voxripple/tls.pem
LoadCredential=tls.key:/etc/voxripple/tls.key
LoadCredential=allowed:/etc/voxripple/allowed
ExecStart=/usr/bin/python3 -I -B -u %d/relay.py --bind 0.0.0.0 --port 8787 --cert %d/tls.pem --key %d/tls.key --allow-file %d/allowed
Restart=on-failure
RestartSec=5s
NoNewPrivileges=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectSystem=strict
ProtectHome=yes
RestrictAddressFamilies=AF_INET AF_UNIX
MemoryMax=192M
TasksMax=16
LimitCORE=0

[Install]
WantedBy=multi-user.target
SERVICE
chmod 644 "$unit"
systemctl daemon-reload
systemd-analyze verify "$unit"

"""

def register(path):
    table = path.read_bytes()
    if len(table) > 8192:
        raise ValueError("准入表过大")
    rows = sorted(item.hex() for item in read_permits(table))
    return BASE + """cd "$home"
test -s tls.key && test -s tls.pem && test -s relay.py && test -s "$unit"
cat > allowed.next <<'APPROVED'
""" + '\n'.join(rows) + """
APPROVED
mv -f allowed.next allowed
systemctl enable voxripple.service
systemctl restart voxripple.service
systemctl is-active --quiet voxripple.service
"""


def plan(ip, mode, allow):
    if not ip.is_global or ip.is_multicast:
        raise ValueError('仅接受新站固定公网 IPv4')
    if mode == 'register' and allow is None:
        raise ValueError('更新准入表须明确选择全部获批指纹')
    if mode == 'fetch' and allow:
        raise ValueError('取回证书不得更新准入表')
    script = setup(str(ip)) if mode == 'deploy' else BASE
    if allow:
        script += register(allow)
    script += '\nprintf "\\nVR_PUBLIC_LEAF\\n"\ncat "$home/tls.pem"\n'
    subprocess.run(['bash', '-n'], input=script.encode(), check=True)
    return script.encode()


def main(args):
    script = plan(args.ip, args.mode, args.allow_file)
    if not re.fullmatch(r'[a-z_][a-z0-9_-]{0,31}', args.user):
        raise ValueError('请提供独立的系统账户名')
    if not args.apply:
        print('预演通过，未连接主机。执行时需显式添加 --apply')
        return
    if args.out is None or args.out.exists() or args.out.is_symlink() or not args.out.parent.is_dir():
        raise ValueError('请为公开叶证书指定未占用的输出目录，父目录需已存在')
    # 只经预先核实过主机密钥的 SSH 传输脚本。无交互认证、无转发，服务私钥始终留在新站。
    command = ['ssh', '-T', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes',
               '-o', 'ClearAllForwardings=yes', '-o', 'ForwardAgent=no', '-o', 'ConnectTimeout=10',
               f'{args.user}@{args.ip}', 'sudo -n /bin/bash -se']
    reply = subprocess.check_output(command, input=script, timeout=120)
    _, marker, leaf = reply.partition(b'\nVR_PUBLIC_LEAF\n')
    if not marker or len(leaf) > 65536:
        raise ValueError('未收到公开叶证书，请用 fetch 检查新站')
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder/'server.der').write_bytes(ssl.PEM_cert_to_DER_cert(leaf.decode('ascii')))
        (folder/'endpoint.txt').write_text(f'{args.ip}:8787\n', encoding='ascii')
        install(str(folder.resolve()), args.out)
    print('站点公开材料已保存。' + ('已加载准入表，请执行健康巡检' if args.allow_file else '请核对准入表及服务状态'))


if __name__ == '__main__':
    os.umask(0o077)
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('mode', choices=['deploy', 'register', 'fetch'])
    cli.add_argument('ip', type=ipaddress.IPv4Address)
    cli.add_argument('--allow-file', type=Path, help='将整表替换为此批批准的线路指纹')
    cli.add_argument('--out', type=Path)
    cli.add_argument('--user', default='admin')
    cli.add_argument('--apply', action='store_true')
    try:
        main(cli.parse_args())
    except (OSError, subprocess.SubprocessError):
        cli.error('未确认操作完成。若已连接，请先用 fetch 核实，勿重复初始化')
    except ValueError as exc:
        cli.error(str(exc))
