#!/usr/bin/env python3
"""只检查部署者提供的站点和证书。用随机未登记线路验证准入，不占用真实线路。"""
import argparse
import base64
import os
from pathlib import Path
import socket
import ssl
import tempfile
import time

from embed import install


def check(station):
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)/'checked'
        install(str(station.resolve()), folder)
        host, port = (folder/'endpoint.txt').read_text('ascii').strip().split(':')
        leaf = (folder/'server.der').read_bytes()
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    tls.minimum_version = ssl.TLSVersion.TLSv1_3
    tls.load_verify_locations(cadata=ssl.DER_cert_to_PEM_cert(leaf))
    tls.verify_flags |= ssl.VERIFY_X509_PARTIAL_CHAIN
    with socket.create_connection((host, int(port)), timeout=6) as sock:
        with tls.wrap_socket(sock, server_hostname=host) as pipe:
            if pipe.getpeercert(binary_form=True) != leaf:
                raise ValueError('叶证书不一致')
            route = base64.urlsafe_b64encode(os.urandom(32)).rstrip(b'=')
            pipe.sendall(b'VR1 M ' + route + b'\n')
            if pipe.recv(1) != b'-':
                raise ValueError('准入未确认')
            return int((ssl.cert_time_to_seconds(pipe.getpeercert()['notAfter']) - time.time()) // 86400)


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('stations', nargs='+', type=Path)
    failed = False
    for index, station in enumerate(cli.parse_args().stations, 1):
        try:
            days = check(station)
            print(f'站点 {index} 通过 TLS 1.3、固定叶证书、拒绝未登记线路，证书剩余 {days} 整天')
            if days < 14:
                print('请准备轮换证书')
        except (OSError, ValueError, SystemExit):
            print(f'站点 {index} 未通过，请核对站点、证书有效期、网络及准入表')
            failed = True
    raise SystemExit(int(failed))
