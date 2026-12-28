#!/usr/bin/env python3
"""言漾自管会合站。仅配对两条出站 TLS 流，不发起连接、不终止内层 TLS、不保存内容。"""
import argparse
import asyncio
import ipaddress
import re
import ssl
from collections import Counter

# 线路号为随机 32 字节的无填充 Base64URL，不能替代端侧的设备认证。
HELLO = re.compile(rb"VR1 ([MP]) ([A-Za-z0-9_-]{42}[AEIMQUYcgkosw048])\n")
MAX_CLIENTS, PER_HOST = 80, 12
GREETING, MEET, IDLE = 8, 50, 110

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
    def __init__(self, wait=MEET):
        self.wait = wait
        self.rooms = {}
        self.counts = Counter()

    async def accept(self, reader, writer):
        host = writer.get_extra_info('peername')[0]
        if not writer.get_extra_info('ssl_object') or self.counts[host] >= PER_HOST or sum(self.counts.values()) >= MAX_CLIENTS:
            writer.close()
            return
        self.counts[host] += 1
        try:
            header = await asyncio.wait_for(reader.readexactly(50), GREETING)
            match = HELLO.fullmatch(header)
            if not match:
                return
            role, route = match.groups()
            room = self.rooms.get(route)
            if room is not None:
                if room.role == role or room.arrival.done():
                    return
                room.arrival.set_result((reader,writer))
                await room.ended.wait()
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
            self.counts[host] -= 1
            if not self.counts[host]:
                del self.counts[host]
            writer.close()
            try:
                await asyncio.wait_for(writer.wait_closed(),3)
            except (asyncio.TimeoutError, OSError):
                pass

    async def listen(self, host, port, certificate, key):
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.minimum_version = ssl.TLSVersion.TLSv1_3
        tls.load_cert_chain(certificate,key)
        return await asyncio.start_server(self.accept,host,port,ssl=tls,
                                          ssl_handshake_timeout=GREETING,limit=65536,backlog=MAX_CLIENTS)

async def serve(args):
    server = await Relay().listen(str(args.bind),args.port,args.cert,args.key)
    async with server:
        print('会合站已启动，等候设备。',flush=True)
        await server.serve_forever()

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bind',type=ipaddress.ip_address,default='127.0.0.1')
    parser.add_argument('--port',type=int,default=8787)
    parser.add_argument('--cert',required=True,help='站点证书链 PEM')
    parser.add_argument('--key',required=True,help='站点私钥 PEM 文件路径')
    cfg=parser.parse_args()
    if not 1 <= cfg.port <= 65535:
        parser.error('端口无效')
    try:
        asyncio.run(serve(cfg))
    except KeyboardInterrupt:
        pass
    except (OSError,ValueError):
        raise SystemExit('无法启动，请检查 TLS 证书、密钥文件、监听地址和端口。') from None
