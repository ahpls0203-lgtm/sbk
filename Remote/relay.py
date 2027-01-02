#!/usr/bin/env python3
"""言漾自管会合站。仅配对两条出站 TLS 流，不发起连接、不终止内层 TLS、不保存内容。"""
import argparse
import asyncio
from hashlib import sha256
import ipaddress
import os
from pathlib import Path
import re
import ssl
from collections import Counter, deque

# 线路号为随机 32 字节的无填充 Base64URL，不能替代端侧的设备认证。
HELLO = re.compile(rb"VR1 ([MP]) ([A-Za-z0-9_-]{42}[AEIMQUYcgkosw048])\n")
MAX_CLIENTS, PER_HOST = 80, 12
GREETING, MEET, IDLE = 8, 50, 110
MAX_ROOMS, BURST, HOST_BURST, WINDOW = MAX_CLIENTS // 2, 160, 24, 10

def read_permits(raw):
    # 指纹由配对后的 Mac 导出。只收固定长度的摘要，不接受线路原串或任意通配符。
    rows = raw.splitlines()
    if not 1 <= len(rows) <= MAX_CLIENTS or any(not re.fullmatch(rb'[0-9a-f]{64}', row) for row in rows):
        raise ValueError('准入表须为每行一个小写线路指纹')
    return frozenset(bytes.fromhex(row.decode('ascii')) for row in rows)

async def pipe(source, dest):
    while True:
        block = await asyncio.wait_for(source.read(32768), IDLE)
        if not block:
            return
        dest.write(block)
        await asyncio.wait_for(dest.drain(), 12)

class Room:
    def __init__(self, role):
        self.role = role
        self.arrival = asyncio.get_running_loop().create_future()
        self.ended = asyncio.Event()

    async def join(self, reader, writer, timeout):
        # 等另一端时同时观察提前关闭。约定收到 + 后才可开始原有的设备 TLS 握手。
        probe = asyncio.create_task(reader.read(1))
        try:
            await asyncio.wait((probe, self.arrival), timeout=timeout, return_when=asyncio.FIRST_COMPLETED)
        finally:
            probe.cancel()
            await asyncio.gather(probe,return_exceptions=True)
        if not probe.cancelled() or not self.arrival.done():
            return
        other, peer = self.arrival.result()
        if reader.at_eof() or other.at_eof() or writer.is_closing() or peer.is_closing():
            return
        writer.write(b'+')
        peer.write(b'+')
        jobs = [asyncio.create_task(pipe(reader,peer)), asyncio.create_task(pipe(other,writer))]
        try:
            await asyncio.wait(jobs, return_when=asyncio.FIRST_COMPLETED)
        finally:
            for job in jobs:
                job.cancel()
            await asyncio.gather(*jobs, return_exceptions=True)

class Relay:
    def __init__(self, wait=MEET, *, permits=None):
        self.wait = wait
        self.permits = permits
        self.rooms = {}
        self.counts = Counter()

        self.handshakes = deque()

    def admit(self, host, now):
        # 仅在事件循环内记短窗口，拒绝的地址不建表。
        while self.handshakes and now - self.handshakes[0][0] >= WINDOW:
            self.handshakes.popleft()
        if len(self.handshakes) >= BURST or sum(h == host for _, h in self.handshakes) >= HOST_BURST:
            return False
        self.handshakes.append((now, host))
        return True

    async def accept(self, reader, writer):
        registered = None
        try:
            peer = writer.get_extra_info('peername')
            if not peer or not peer[0] or not writer.get_extra_info('ssl_object'):
                return
            host = peer[0]
            if (self.counts[host] >= PER_HOST or sum(self.counts.values()) >= MAX_CLIENTS
                    or not self.admit(host, asyncio.get_running_loop().time())):
                return
            self.counts[host] += 1
            registered = host
            header = await asyncio.wait_for(reader.readexactly(50), GREETING)
            match = HELLO.fullmatch(header)
            if not match:
                return
            role, route = match.groups()
            # 先准入，再分配等候室。区别于短暂断网，仅发拒绝标记，不回送任何标识。
            if self.permits is not None and sha256(route).digest() not in self.permits:
                writer.write(b'-')
                await asyncio.wait_for(writer.drain(), GREETING)
                return
            room = self.rooms.get(route)
            if room is not None:
                if room.role == role or room.arrival.done():
                    return
                room.arrival.set_result((reader,writer))
                await room.ended.wait()
                return
            if len(self.rooms) >= MAX_ROOMS:
                return
            room = self.rooms[route] = Room(role)
            try:
                await room.join(reader,writer,self.wait)
            finally:
                del self.rooms[route]
                room.ended.set()
        except (asyncio.IncompleteReadError, asyncio.TimeoutError, OSError):
            pass
        finally:
            if registered is not None:
                self.counts[registered] -= 1
                if not self.counts[registered]:
                    del self.counts[registered]
            writer.close()
            try:
                await asyncio.wait_for(writer.wait_closed(),3)
            except (asyncio.TimeoutError, OSError):
                writer.transport.abort()
            except asyncio.CancelledError:
                writer.transport.abort()
                raise

    async def listen(self, host, port, certificate, key):
        if not self.permits and not ipaddress.ip_address(host).is_loopback:
            raise ValueError('非回环监听须先设置线路准入表')
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.minimum_version = ssl.TLSVersion.TLSv1_3
        tls.load_cert_chain(certificate,key)
        return await asyncio.start_server(self.accept,host,port,ssl=tls,
                                          ssl_handshake_timeout=GREETING,limit=65536,backlog=MAX_CLIENTS)

async def serve(args):
    permits = None
    if args.allow_file or args.allow_env:
        try:
            if args.allow_env:
                payload = os.environ.pop('VOXRIPPLE_ALLOW_SHA256', '').encode('ascii')
            else:
                with args.allow_file.open('rb') as source:
                    payload = source.read(8192)
            permits = read_permits(payload)
        except (OSError, ValueError):
            raise SystemExit('无法读取线路准入表。请使用 Mac 导出的指纹，每行一项，最多 80 项。') from None
    if not args.bind.is_loopback and not permits:
        raise SystemExit('拒绝对外监听，请通过 --allow-file 或 --allow-env 指定已批准的线路指纹。')
    server = await Relay(permits=permits).listen(str(args.bind),args.port,args.cert,args.key)
    async with server:
        print('会合站已启动，等候设备。',flush=True)
        await server.serve_forever()

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bind',type=ipaddress.ip_address,default='127.0.0.1')
    parser.add_argument('--port',type=int,default=8787)
    parser.add_argument('--cert',required=True,help='站点证书链 PEM')
    parser.add_argument('--key',required=True,help='站点私钥 PEM 文件路径')
    admission=parser.add_mutually_exclusive_group()
    admission.add_argument('--allow-file',type=Path,help='配对后由 Mac 导出的线路指纹表')
    admission.add_argument('--allow-env',action='store_true',help='从 VOXRIPPLE_ALLOW_SHA256 读取线路指纹表')
    cfg=parser.parse_args()
    if not 1 <= cfg.port <= 65535:
        parser.error('端口无效')
    try:
        asyncio.run(serve(cfg))
    except KeyboardInterrupt:
        pass
    except (OSError,ValueError):
        raise SystemExit('无法启动，请检查 TLS 证书、密钥文件、监听地址和端口。') from None
