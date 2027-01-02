#!/usr/bin/env python3
"""在离线 Mac 上生成签名身份或签发可热切的会合站清单。不读取设备身份和服务端私钥。"""
import argparse
import base64
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import time

from embed import install

SIGNER = ['xcrun', 'swift', str(Path(__file__).with_name('Sign.swift'))]


def encode(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def signed(keys, serial, expires, stations, previous):
    if not 0 < serial < 2**63 or not time.time() < expires < 2**63:
        raise ValueError('版本须为正整数，到期时间须晚于当前时间')
    if not 1 <= len(stations) <= 2 or len(previous) > 8:
        raise ValueError('需要主站、可选一处备用站和至多八个原站')
    # 旧叶证书即使已过期也可用于指认原配对，不将它当作有效连接目标。
    origins = []
    for path in previous:
        cert = path.read_bytes()
        if subprocess.check_output(['openssl', 'x509', '-inform', 'DER', '-outform', 'DER'], input=cert) != cert:
            raise ValueError('原站须为单张 DER 叶证书')
        origins.append(encode(hashlib.sha256(cert).digest()))
    if len(set(origins)) != len(origins):
        raise ValueError('原站重复')
    header = f"VRST1 {serial} {expires} {','.join(origins) or '-'}"
    rows, endpoints, certs = [header], set(), set()
    with tempfile.TemporaryDirectory() as tmp:
        for index, station in enumerate(stations):
            checked = Path(tmp) / str(index)
            install(str(station.resolve()), checked)
            address = (checked / 'endpoint.txt').read_text('ascii').strip()
            cert = (checked / 'server.der').read_bytes()
            if address in endpoints or cert in certs:
                raise ValueError('主备站须使用独立地址和证书')
            endpoints.add(address)
            certs.add(cert)
            rows.append(address + ' ' + encode(cert))
    body = ('\n'.join(rows) + '\n').encode('ascii')
    signature = subprocess.check_output([*SIGNER, 'sign', keys], input=body)
    if len(signature) != 87 or not signature.endswith(b'\n'):
        raise ValueError('签名异常')
    return body + signature


if __name__ == '__main__':
    os.umask(0o077)
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(dest='op', required=True)
    commands.add_parser('init').add_argument('keys', type=Path)
    issue = commands.add_parser('sign')
    issue.add_argument('keys', type=Path)
    issue.add_argument('stations', type=Path, nargs='+')
    issue.add_argument('--from-der', action='append', type=Path, default=[])
    issue.add_argument('--serial', type=int, required=True)
    issue.add_argument('--expires', type=int, required=True, help='UTC 到期时间，Unix 秒')
    issue.add_argument('--out', type=Path, required=True)
    args = cli.parse_args()
    try:
        if args.op == 'init':
            subprocess.run([*SIGNER, 'init', args.keys.resolve()], check=True)
        else:
            payload = signed(args.keys.resolve(), args.serial, args.expires, args.stations, args.from_der)
            with args.out.open('xb') as stream:
                stream.write(payload)
            print('签发完成，请分别交付公钥和清单，独立核验公钥指纹')
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        cli.error(str(exc) if isinstance(exc, ValueError) else '签发失败，请检查路径、权限、证书或 Swift 环境')
