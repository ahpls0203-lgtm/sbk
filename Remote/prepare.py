#!/usr/bin/env python3
"""离线生成言漾 VoxRipple 专用的 frp 配置。脚本不启动服务，不修改防火墙。"""
import argparse
import ipaddress
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
RELAY_NAME = 'relay.voicepen.invalid'
LOCAL_PORT = 38917


def address(value):
    address = ipaddress.IPv4Address(value)
    if address.is_multicast or address.is_unspecified or address.is_reserved or address.is_link_local:
        raise ValueError('请选择具体的单播地址')
    return str(address)


def private_host(host):
    ip = ipaddress.IPv4Address(address(host))
    allowed = ('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '100.64.0.0/10', '127.0.0.1/32')
    if not any(ip in ipaddress.ip_network(net) for net in allowed):
        raise ValueError('只允许转发本机言漾 VoxRipple 的私网监听地址')
    return str(ip)


def relay_name(host):
    if re.fullmatch(r'[0-9.]+', host):
        return address(host)
    label = r'[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
    if len(host) > 253 or not re.fullmatch(rf'{label}(?:\.{label})+', host):
        raise ValueError('请输入自管主机的完整域名或 IPv4 地址')
    return host


def issue(root):
    def tls(*args):
        subprocess.run(['openssl', *args], cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, check=True, env={**os.environ, 'HOME': str(root), 'RANDFILE': str(root/'.rnd')})

    # 每套配置独用一个短期 CA。签发后不保留 CA 私钥，到期重新生成并替换两端。
    (root/'ca.cnf').write_text('''[req]
distinguished_name=dn
x509_extensions=ext
[dn]
[ext]
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
''')
    tls('req', '-new', '-x509', '-newkey', 'rsa:3072', '-nodes', '-sha256', '-days', '366',
        '-config', 'ca.cnf', '-subj', '/CN=VoicePen Relay Authority', '-keyout', 'ca.key', '-out', 'ca.crt')
    token = secrets.token_hex(32)
    for role, name, purpose in [('server', RELAY_NAME, 'serverAuth'), ('mac', 'client.voicepen.invalid', 'clientAuth')]:
        folder = root/role
        folder.mkdir(mode=0o700)
        (folder/'token').write_text(token)
        (folder/'ca.crt').write_bytes((root/'ca.crt').read_bytes())
        (root/'ext.cnf').write_text(f'''basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage={purpose}
subjectAltName=DNS:{name}
''')
        tls('req', '-new', '-newkey', 'rsa:2048', '-nodes', '-sha256', '-subj', '/CN='+name,
            '-keyout', role+'/peer.key', '-out', 'peer.csr')
        tls('x509', '-req', '-in', 'peer.csr', '-CA', 'ca.crt', '-CAkey', 'ca.key',
            '-set_serial', str(secrets.randbits(120)+1), '-sha256', '-days', '365', '-extfile', 'ext.cnf',
            '-out', role+'/peer.crt')
        tls('verify', '-CAfile', 'ca.crt', '-purpose', 'sslserver' if role=='server' else 'sslclient', role+'/peer.crt')


def generate(out, relay, bind, mac, control, mobile, tools=None):
    local = LOCAL_PORT
    relay, bind, mac = relay_name(relay), address(bind), private_host(mac)
    if control == mobile or not all(1024 <= port <= 65535 for port in (control, mobile, local)):
        raise ValueError('控制和手机端口须不同，且位于非特权端口范围')
    if out.exists() or out.is_symlink():
        raise ValueError('目标已存在，不覆盖原身份')
    common = '''auth.method = "token"
auth.additionalScopes = ["HeartBeats", "NewWorkConns"]
auth.tokenSource.type = "file"
auth.tokenSource.file.path = "./token"
transport.tls.certFile = "./peer.crt"
transport.tls.keyFile = "./peer.key"
transport.tls.trustedCaFile = "./ca.crt"
log.level = "warn"
'''
    server = f'''bindAddr = "{bind}"
bindPort = {control}
proxyBindAddr = "{bind}"
allowPorts = [{{ single = {mobile} }}]
maxPortsPerClient = 1
transport.tls.force = true
''' + common
    client = f'''serverAddr = "{relay}"
serverPort = {control}
transport.tls.enable = true
transport.tls.serverName = "{RELAY_NAME}"
''' + common + f'''
[[proxies]]
name = "voicepen"
type = "tcp"
localIP = "{mac}"
localPort = {local}
remotePort = {mobile}
'''
    with tempfile.TemporaryDirectory(dir=out.parent) as scratch:
        work = Path(scratch)
        issue(work)
        for folder, binary, text in [('server', 'frps', server), ('mac', 'frpc', client)]:
            target = work/folder
            (target/(binary+'.toml')).write_text(text)
            for path in target.iterdir():
                path.chmod(0o600)
            if tools:
                subprocess.run([str(tools/binary), 'verify', '-c', binary+'.toml'], cwd=target,
                               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        out.mkdir(mode=0o700)
        for folder in ('server','mac'):
            (work/folder).rename(out/folder)


def main():
    os.umask(0o077)
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--check', action='store_true', help='离线验证，临时身份用完即清')
    cli.add_argument('--relay', help='手机和 Mac 使用的自管中继地址')
    cli.add_argument('--bind', default='127.0.0.1', help='服务器上具体的监听 IPv4，默认仅本机')
    cli.add_argument('--mac', help='言漾 VoxRipple 配对窗口显示的本机私网地址')
    cli.add_argument('--control', type=int, default=38918)
    cli.add_argument('--mobile', type=int, default=38919)
    cli.add_argument('--out', type=Path, help='新的私密目录')
    args = cli.parse_args()
    if args.check:
        if args.relay or args.mac or args.out or args.bind != '127.0.0.1':
            cli.error('自检与生产参数不能混用')
        (ROOT/'.build').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT/'.build') as tmp:
            local = '127.0.0.1'
            generate(Path(tmp)/'test', local, local, local, 38918, 38919, ROOT.parent/'.tools/frp')
            for side, name in [('server','frps'), ('mac','frpc')]:
                folder = Path(tmp)/'test'/side
                text = (folder/(name+'.toml')).read_text()
                if any(item.stat().st_mode & 0o077 for item in folder.iterdir()):
                    raise ValueError('私密文件权限异常')
                if set(item.name for item in folder.iterdir()) != {'peer.key','peer.crt','ca.crt','token',name+'.toml'}:
                    raise ValueError('部署材料范围异常')
                required = ('transport.tls.trustedCaFile', 'auth.tokenSource.file.path', 'transport.tls.certFile')
                expected = ('transport.tls.force = true', 'maxPortsPerClient = 1', 'allowPorts = [{ single = 38919 }]') if side == 'server' else (
                    'transport.tls.serverName', 'localPort = 38917', 'remotePort = 38919')
                if not all(item in text for item in required+expected) or 'auth.token =' in text or 'webServer' in text:
                    raise ValueError('转发或身份限制缺失')
            for bad in ('0.0.0.0', '203.0.113.10', 'example.org', '127.0.0.1\n'):
                try:
                    private_host(bad)
                except ValueError:
                    continue
                raise ValueError('私网地址边界异常')
        print('PASS 离线临时身份、双向证书用途、私网目标限制和 frps/frpc 严格配置校验。未启动服务。')
        return
    if not args.out or not args.mac or not args.relay:
        cli.error('请同时提供 --out、--mac 和 --relay')
    generate(args.out, args.relay, args.bind, args.mac, args.control, args.mobile)
    print('配置已生成，尚未启动。只将 server 目录通过已有安全渠道交给自管主机，mac 目录留在本机。')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error) if isinstance(error, ValueError) else '生成或校验未完成，请检查路径、权限与依赖。')
