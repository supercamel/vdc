"""Test-only WebSocket and UDP loopback gateway for two unmodified SQGI call sessions."""
import asyncio
import json
import os
import re
import socket
import struct
import websockets
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives import hashes, serialization

def vector(data):
    size = len(data)
    return (bytes([size]) if size < 64 else struct.pack(">H", 0x4000 + size)) + data


class Gateway:
    """Fixture for the external sender of an MLS Add proposal at epoch zero."""
    def __init__(self):
        self.signer = ec.generate_private_key(ec.SECP256R1())
        public = self.signer.public_key().public_bytes(
            serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        self.external = vector(public) + b"\0\1" + vector(b"test")

    def proposal(self, package):
        header = struct.pack(">HH", 1, 1)
        framed = (vector(struct.pack(">Q", 123)) + bytes(8) + b"\x02" + bytes(4)
                  + vector(b"") + b"\x02\x00\x01" + package)
        signed = vector(b"MLS 1.0 FramedContentTBS") + vector(header + framed)
        signature = self.signer.sign(signed, ec.ECDSA(hashes.SHA256()))
        return vector(header + framed + vector(signature))


async def main():
    group = Gateway()
    peers, packages, addresses, subscriptions = {}, {}, {}, {}
    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    udp.bind(("127.0.0.1", 0))
    udp.setblocking(False)

    async def relay():
        loop = asyncio.get_running_loop()
        while True:
            data, addr = await loop.sock_recvfrom(udp, 65536)
            if data.startswith(b"\0\1\0F") and len(data) == 74:
                addresses[addr] = str(int.from_bytes(data[4:8], "big") // 10)
                reply = b"\0\2" + data[2:8] + struct.pack(">64sH", b"127.0.0.1", addr[1])
                udp.sendto(reply, addr)
            elif len(data) >= 12:
                for listener, uid in addresses.items():
                    wants = subscriptions.get(uid, {})
                    if addr != listener and wants.get(str(int.from_bytes(data[8:12], "big")), wants.get("any", 100)):
                        udp.sendto(data, listener)

    async def gateway(ws, path):
        uid = path[1:]
        peers[uid] = ws
        other = "20" if uid == "10" else "10"

        async def send(op, **data):
            await ws.send(json.dumps(dict(op=op, d=data)))

        mode = "aead_xchacha20_poly1305_rtpsize"
        await send(8, heartbeat_interval=10000)
        async for msg in ws:
            if isinstance(msg, bytes):
                if msg[0] == 26:
                    packages[uid] = msg[1:]
                    if len(packages) == 2:
                        await peers["10"].send(b"\x00\x02\x1b\x00" + group.proposal(packages["20"]))
                elif msg[0] == 28:
                    # One referenced proposal, variable DER signature and two SHA-256 tags.
                    split = 67 + (int.from_bytes(msg[65:67], "big") & 0x3fff) + 2 * 33
                    assert msg[split:split+2] == b"\0\2"
                    await ws.send(b"\0\3\x1d\0\0" + msg[1:split])
                    await peers["20"].send(b"\0\3\x1e\0\0" + msg[split:])
                continue
            data = json.loads(msg)
            if data["op"] == 0:
                await send(2, ip="127.0.0.1", port=udp.getsockname()[1], ssrc=int(uid)*10, modes=[mode])
            elif data["op"] == 1:
                await send(11, user_ids=[other])
                await ws.send(b"\0\1\x19" + group.external)
                await send(4, mode=mode, secret_key=list(range(32)), dave_protocol_version=1)
            elif data["op"] == 15:
                subscriptions[uid] = data["d"]
            elif data["op"] in (5, 12) and other in peers:
                data["d"]["user_id"] = uid
                await peers[other].send(json.dumps(data))

    async with websockets.serve(gateway, "127.0.0.1", 0) as server:
        port = str(server.sockets[0].getsockname()[1])
        task = asyncio.create_task(relay())
        async def peer(uid):
            proc = await asyncio.create_subprocess_exec(
                "sqgi", "tests/media_peer.nut", stdout=asyncio.subprocess.PIPE,
                env=dict(os.environ, PORT=port, PEER=uid, VDC_TEST_TONE="1"))
            output, _ = await asyncio.wait_for(proc.communicate(), timeout=12)
            print(uid, output.decode().strip())
            return dict((k, int(v)) for k, v in re.findall(r"(\w+)=(\d+)", output.decode()))
        results = await asyncio.gather(peer("10"), peer("20"))
        task.cancel()
        udp.close()
        for result in results:
            assert result["playback"] > 50 and result["outgoing"] > 50
            assert result["frames"] > 5 and result["levels"] > 5

asyncio.run(main())
