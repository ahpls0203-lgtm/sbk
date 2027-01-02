"""两台 TLS 回环站、Mac 和手机生产连接核心。只生成临时身份，不使用真实站点或实体手机。"""
import asyncio
import base64
import hashlib
import ipaddress
import os
from pathlib import Path
import ssl
import subprocess
import tempfile
import time
from deploy import plan
from health import check
from relay import Relay
from sites import signed, SIGNER


class Rooms(dict):
    def __init__(self):
        super().__init__()
        self.registrations = 0

    def __setitem__(self, key, value):
        self.registrations += 1
        super().__setitem__(key, value)


def certificate(folder):
    folder.mkdir()
    config = folder/'tls.cnf'
    config.write_text('[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ext\n[dn]\nCN=localhost\n[ext]\n'
                      'subjectAltName=IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\n'
                      'keyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n')
    cert, key = folder/'cert.pem', folder/'tls.key'
    subprocess.run(['openssl','req','-new','-newkey','rsa:2048','-x509','-nodes','-days','2','-config',config,
                    '-keyout',key,'-out',cert],check=True,stderr=subprocess.DEVNULL)
    (folder/'server.der').write_bytes(ssl.PEM_cert_to_DER_cert(cert.read_text()))
    return cert, key


async def run(root, exe, mobile):
    route = base64.urlsafe_b64encode(os.urandom(32)).rstrip(b'=')
    (root/'test-id').write_bytes(route)
    permit = hashlib.sha256(route).digest()
    approved = root/'test-permit'
    approved.write_text(permit.hex()+'\n')
    script = plan(ipaddress.IPv4Address('11.22.33.55'), 'deploy', approved)
    assert b'DynamicUser=yes' in script and b'--allow-file' in script and route not in script
    print('PASS 新站部署脚本离线语法、最小权限与准入表预演，未调用 SSH', flush=True)
    stations = [root/'primary',root/'backup']
    servers, probes = [], []
    try:
        for folder in stations:
            cert, key = certificate(folder)
            probe = Relay(permits={permit})
            probe.rooms = Rooms()
            probes.append(probe)
            server = await probe.listen('127.0.0.1',0,cert,key)
            servers.append(server)
            (folder/'endpoint.txt').write_text('127.0.0.1:'+str(server.sockets[0].getsockname()[1])+'\n')
            assert await asyncio.to_thread(check, folder) >= 0
        print('PASS 两站 TLS 1.3 固定叶证书与未登记线路拒绝巡检',flush=True)
        certificate(root/'old')
        prior = root/'previous.der'
        prior.write_bytes((root/'old/server.der').read_bytes())
        keys = root/'keys'
        subprocess.run([*SIGNER, 'init', keys], check=True, stdout=subprocess.DEVNULL)
        expiry = int(time.time())+3600
        for serial, name in enumerate(['first','second'],1):
            (root/(name+'.vrsites')).write_bytes(signed(keys,serial,expiry,stations,[prior]))
        expired = (root/'second.vrsites').read_bytes().splitlines(keepends=True)
        body = b''.join(expired[:-1]).replace(str(expiry).encode(), b'1', 1)
        (root/'expired.vrsites').write_bytes(body + subprocess.check_output([*SIGNER,'sign',keys],input=body))
        (root/'foreign.vrsites').write_bytes(signed(keys,3,expiry,stations,[]))
        rows=b''.join(expired[:-1]).splitlines(keepends=True)
        for name,body in [('mismatch', b''.join(rows).replace(b'127.0.0.1:',b'127.0.0.2:',1)),
                          ('duplicate',rows[0]+rows[1]+rows[2].split(b' ')[0]+b' '+rows[1].split(b' ')[1])]:
            (root/(name+'.vrsites')).write_bytes(body+subprocess.check_output([*SIGNER,'sign',keys],input=body))
        env=dict(os.environ,HOME=str(root),CFFIXED_USER_HOME=str(root))
        clients=[]
        try:
            for cmd in [[exe,root],mobile]:
                clients.append(await asyncio.create_subprocess_exec(*cmd,env=env))
            assert await asyncio.wait_for(asyncio.gather(*(p.wait() for p in clients)),30) == [0,0]
        finally:
            for client in clients:
                if client.returncode is None:
                    client.kill()
                    await client.wait()
        await asyncio.sleep(.25)
        assert [p.rooms.registrations for p in probes] == [2,1] and not any(p.rooms for p in probes)
        print('PASS 服务端实际登记主站两次、备用一次、停机后房间清空')
    finally:
        for server in servers:
            server.close()
            await server.wait_closed()


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('禁止跳过断言')
    root = Path(__file__).resolve().parents[1]
    (root/'.build').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root/'.build') as temp:
        exe = Path(temp)/'Stations'
        files = ['Peer','Direct','RelayManifest','Speech','Capture','Bailian','Writing','KeyInput','Delivery','PhoneImage','PhoneBridge']
        subprocess.run(['xcrun','swiftc','-swift-version','5','-warnings-as-errors','-parse-as-library',
                        '-import-objc-header','Sources/Quiet.h', *['Sources/'+name+'.swift' for name in files],
                        'Tests/Stations.swift','-o',exe],cwd=root/'Mac',check=True)
        jdk=root/'.tools/jdk/bin'
        src=root/'Android/src/local/sbk/mobile'
        library=Path(temp)/'verify.jar'
        subprocess.run([root/'Android/ed25519.sh',library],check=True)
        subprocess.run([jdk/'javac','--release','8','-encoding','UTF-8','-Xlint:all,-options','-Werror',
                        '-cp',library,'-d',temp,*[src/(f+'.java') for f in ('Link','Wire','Direct','Stations')],
                        root/'Android/tests/StationChecks.java'],check=True)
        asyncio.run(run(Path(temp),exe,[jdk/'java','-Duser.home='+temp,'-cp',temp+os.pathsep+str(library),
                                        'local.sbk.mobile.StationChecks',temp]))
