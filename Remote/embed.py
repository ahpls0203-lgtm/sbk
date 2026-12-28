"""部署者在构建时显式预置一个会合站。普通安装包没有默认站点。"""
import ipaddress
import os
from pathlib import Path
import re
import subprocess
import sys


def install(folder, target):
    if target.exists() or target.is_symlink():
        raise SystemExit("拒绝使用已有的站点资源，请从干净资源目录构建")
    if folder is None:
        return
    root = Path(folder)
    if not root.is_absolute() or not root.is_dir():
        raise SystemExit("SBK_RELAY_DIR 须为站点资源绝对目录")
    endpoint = (root / 'endpoint.txt').read_text(encoding='ascii').removesuffix('\n')
    host, _, port = endpoint.partition(':')
    labels = host.split('.')
    if (len(host) > 253 or any(not re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', label)
                              for label in labels) or not re.fullmatch(r'[1-9][0-9]{0,4}', port)
            or int(port) > 65535):
        raise SystemExit("会合站地址应为小写域名或 IPv4 加端口")
    if labels[-1].isdigit():
        ipaddress.IPv4Address(host)
        san = 'IP Address:' + host
    else:
        if host != 'localhost' and (len(labels) < 2 or not labels[-1][0].isalpha()):
            raise SystemExit("会合站须使用完整域名")
        san = 'DNS:' + host
    cert = (root / 'server.der').read_bytes()
    if not 256 <= len(cert) <= 32768:
        raise SystemExit("会合站证书尺寸异常")
    encoded = subprocess.check_output(['openssl', 'x509', '-inform', 'DER', '-outform', 'DER'], input=cert)
    if encoded != cert:
        raise SystemExit("仅允许一张 DER 格式的公开叶证书")
    info = subprocess.check_output(['openssl', 'x509', '-inform', 'DER', '-noout', '-text'], input=cert)
    text = info.decode('utf-8', errors='replace')
    names = re.search(r'X509v3 Subject Alternative Name:[^\n]*\n\s*([^\n]+)', text)
    if not names or san.lower() not in {name.strip().lower() for name in names[1].split(',')}:
        raise SystemExit("站点证书须列出与预置地址相同的域名或 IPv4")
    if not re.search(r'X509v3 Extended Key Usage:[^\n]*\n\s*[^\n]*TLS Web Server Authentication', text):
        raise SystemExit("会合站证书缺少 TLS 服务器认证用途")
    subprocess.run(['openssl', 'x509', '-inform', 'DER', '-noout', '-checkend', '0'],
                   input=cert, check=True, stdout=subprocess.DEVNULL)
    target.mkdir()
    (target / 'endpoint.txt').write_bytes((endpoint + '\n').encode('ascii'))
    (target / 'server.der').write_bytes(cert)


if __name__ == '__main__':
    install(os.environ.get('SBK_RELAY_DIR'), Path(sys.argv[1]) / 'Relay')
