"""使用内存流核对会合站边界，零外连。"""
import asyncio
from relay import Relay, HOST_BURST, WINDOW, MAX_ROOMS

class Sink:
    def __init__(self, peer):
        self.peer, self.closed, self.waited = peer, False, False

    def get_extra_info(self, key):
        return self.peer if key == 'peername' else True

    def close(self):
        self.closed = True

    async def wait_closed(self):
        self.waited = True

async def check():
    relay = Relay()
    assert all(relay.admit('local', 0) for _ in range(HOST_BURST))
    assert not relay.admit('local', 1) and relay.admit('local', WINDOW)
    relay.rooms = {n: None for n in range(MAX_ROOMS)}
    for peer in [None, (), ('local', 1)]:
        reader = asyncio.StreamReader()
        reader.feed_data(b'VR1 M ' + b'A'*43 + b'\n')
        writer = Sink(peer)
        await relay.accept(reader, writer)
        assert writer.closed and writer.waited and not relay.counts and len(relay.rooms)==MAX_ROOMS
    relay.rooms.clear()
    writer = Sink(('local', 1))
    task = asyncio.create_task(relay.accept(asyncio.StreamReader(), writer))
    await asyncio.sleep(0)
    task.cancel()
    await asyncio.gather(task, return_exceptions=True)
    assert writer.waited and not relay.counts
    print('PASS 中继空地址、握手窗口、房间上限与取消回收')

if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('禁止跳过断言')
    asyncio.run(check())
