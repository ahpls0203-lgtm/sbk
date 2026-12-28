"""仅用测试标识和临时用户目录，独立进程演练竞争、旧版后启动与退出释放。"""
import os
import plistlib
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import uuid

identifier = 'local.sbk.guardcheck.' + str(uuid.uuid4())
live = []


def bundle(name, version, owner):
    path = stage/(name+'.app')/'Contents'
    (path/'MacOS').mkdir(parents=True)
    info = dict(CFBundleIdentifier=identifier, CFBundleExecutable='InstanceProbe', CFBundleName=name,
                LSUIElement=True, CFBundlePackageType='APPL', CFBundleShortVersionString=version)
    if owner:
        info['VoicePenOwnsLock'] = True
    (path/'Info.plist').write_bytes(plistlib.dumps(info))
    binary = path/'MacOS/InstanceProbe'
    shutil.copy2('.build/InstanceProbe',binary)
    subprocess.run(['codesign','--force','--sign','-','--timestamp=none',path.parent],check=True,
                   stderr=subprocess.DEVNULL)
    return binary


def start(binary):
    child = subprocess.Popen([binary,stage/'probe.lock'],env=env,stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE,bufsize=0)
    live.append(child)
    return child


def receive(child):
    if not select.select([child.stdout],[],[],10)[0]:
        raise TimeoutError('实例探针未按时返回')
    return child.stdout.readline().decode().strip()


def stop(child):
    if child.poll() is None:
        child.stdin.write(b'STOP\n')
        child.wait(timeout=6)
    live.remove(child)


with tempfile.TemporaryDirectory(dir=Path('.build').resolve()) as scratch:
    stage = Path(scratch)
    (stage/'Library/Preferences').mkdir(parents=True)
    env = dict(os.environ, HOME=scratch, CFFIXED_USER_HOME=scratch, TMPDIR=scratch+'/')
    new = bundle('Owner','0.3.1',True)
    old = bundle('Legacy','0.1.1',False)
    try:
        one,two = start(new),start(new)
        result = [receive(one),receive(two)]
        assert result.count('OWNER') == 1 and any(x.startswith('BLOCKED ') for x in result), result
        stop(one)
        stop(two)
        print('PASS 同标识进程竞争仅一个持锁')
        old_app = start(old)
        assert receive(old_app)=='LEGACY'
        attempt = start(new)
        reply = receive(attempt)
        assert reply.startswith('BLOCKED ') and '0.1.1' in reply, reply
        stop(attempt)
        stop(old_app)
        print('PASS 旧版先开，拒绝新版并给出旧版本号')
        owner = start(new)
        assert receive(owner)=='OWNER'
        extra = start(old)
        assert receive(extra)=='LEGACY'
        reply = receive(owner)
        assert reply.startswith('PAUSED ') and '0.1.1' in reply, reply
        stop(extra)
        owner.stdin.write(b'STATE\n')
        assert receive(owner)=='INACTIVE'
        stop(owner)
        again = start(new)
        assert receive(again)=='OWNER'
        stop(again)
        print('PASS 旧版后开自动暂停，旧版离开不自启，重开正常接管')
    finally:
        for item in live[:]:
            stop(item)
