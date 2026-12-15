"""Offline voice gateway, two DAVE peers and synthetic GStreamer devices."""
import asyncio
import json
import os
import platform
from pathlib import Path
import secrets
import socket
import struct
import sys
from unittest.mock import patch

from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives import hashes, serialization
from nacl.bindings import crypto_aead_xchacha20poly1305_ietf_decrypt

root = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(root / "native"), str(root / "build" / platform.machine() /
                f"voice-py{sys.version_info.major}{sys.version_info.minor}")]
import davey
import voice
import voice_media as media
from voice_media import Gst


def vector(data):
    size = len(data)
    return (bytes([size]) if size < 64 else struct.pack(">H", 0x4000 + size)) + data


class Gateway:
    """Fixture for the external sender of an MLS Add proposal at epoch zero."""
    def __init__(self):
        self.sent = []
        self.wants = {}
        self.listener = None
        self.signer = ec.generate_private_key(ec.SECP256R1())
        public = self.signer.public_key().public_bytes(
            serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        self.external = vector(public) + b"\0\1" + vector(b"test")

    async def send(self, data):
        msg = json.loads(data) if isinstance(data, str) else data
        self.sent.append(msg)
        if isinstance(msg, dict) and msg["op"] == 15:
            self.wants = msg["d"]
        if isinstance(msg, dict) and msg["op"] == 5 and self.listener:
            await self.listener.message(json.dumps(dict(op=5, d=dict(msg["d"], user_id=self.uid))))

    def proposal(self, package):
        header = struct.pack(">HH", 1, 1)
        framed = (vector(struct.pack(">Q", 123)) + bytes(8) + b"\x02" + bytes(4)
                  + vector(b"") + b"\x02\x00\x01" + package)
        signed = vector(b"MLS 1.0 FramedContentTBS") + vector(header + framed)
        signature = self.signer.sign(signed, ec.ECDSA(hashes.SHA256()))
        return vector(header + framed + vector(signature))


async def test_two_way_voice(call, other, server, addr):
    """Route both microphones through the subscriptions the clients actually sent."""
    peer = voice.Call(dict(stream=False, user_id="20"))
    peer.ws, peer.session, peer.udp, peer.audio = Gateway(), other, server, 88
    peer.rtp = media.Transport(call.rtp.key, 88, 90, None)

    def route(listener, send):
        def forward(packet):
            ssrc = str(int.from_bytes(packet[8:12], "big"))
            if listener.ws.wants.get(ssrc, listener.ws.wants.get("any", 100)):
                send(packet)
        return forward

    call.rtp.send = route(peer, call.udp.send)
    peer.rtp.send = route(call, lambda packet: server.sendto(packet, addr))
    calls = (call, peer)
    mic = media.microphone
    tasks = []

    async def check_audio(stage):
        received = [0, 0]
        for _ in range(110):
            await asyncio.sleep(.015)
            for task in tasks:
                if task.done():
                    task.result()
            for i, listener in enumerate(calls):
                pipe = listener.playback.pipes.get(calls[1-i].audio)
                if pipe:
                    pcm = media.pull(pipe.get_by_name("pcm"))
                    if pcm and any(pcm):
                        received[i] += 1
            if min(received) >= 50:
                return
        raise AssertionError((stage, received, [c.ws.wants for c in calls]))

    with patch.object(media, "microphone", lambda **opts: mic("audiotestsrc is-live=true", **opts)), \
         patch.object(voice, "report"):
        try:
            for sender, listener in ((call, peer), (peer, call)):
                sender.ws.listener = listener
                sender.ws.uid = sender.options["user_id"]
                sender.playback = media.Playback("appsink name=pcm sync=false")
                reader = asyncio.StreamReader()
                reader.feed_data(b'{"muted":false,"deaf":false,"camera":null}\n')
                reader.feed_eof()
                await sender.controls(reader)
                tasks.extend([asyncio.create_task(sender.capture()), asyncio.create_task(sender.receive())])
            await check_audio("voice only")
            for closed in (True, False):
                reader = asyncio.StreamReader()
                reader.feed_data(json.dumps(dict(muted=closed, deaf=False, camera=None)).encode() + b"\n")
                reader.feed_eof()
                await call.controls(reader)
                if closed:
                    before = call.audio_counts.copy()
                    await asyncio.sleep(.25)
                    assert not call.speaking and "mic" not in call.pipes
                    assert call.audio_counts["outgoing"] == before["outgoing"]
                    assert call.audio_counts["decrypted"] > before["decrypted"]
                else:
                    await check_audio("push-to-talk resumed")
            print("PTT release closed capture, preserved incoming audio and resumed cleanly")
            assert not call.ws.wants and not peer.ws.wants
            await call.message('{"op":12,"d":{"user_id":"20","audio_ssrc":88,"streams":'
                               '[{"ssrc":89,"quality":50},{"ssrc":90,"quality":100}]}}')
            assert call.ws.wants["89"] == call.ws.wants["90"] == 0
            for action in ("camera", "stop"):
                reader = asyncio.StreamReader()
                reader.feed_data(json.dumps(dict(watch=action, target="20", view=1)).encode() + b"\n")
                reader.feed_eof()
                await call.controls(reader)
                assert call.ws.wants["any"] == 100 and call.ws.wants["89"] == 0
                assert call.ws.wants["90"] == (100 if action == "camera" else 0)
                await check_audio(action)
            await call.message('{"op":13,"d":{"user_id":"20"}}')
            assert "90" not in call.ws.wants
            print("Two-way encrypted voice passed before, during and after video selection")
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            for c in calls:
                c.ws.listener = None
                c.stop("mic")
                c.playback.stop()
                c.speaking = False


async def test_quiet_join(call, other):
    """Check the outgoing wire format independently of the app's RTP parser."""
    def encode(wave):
        pipe = media.microphone(f"audiotestsrc wave={wave} num-buffers=3")
        try:
            sample = pipe.get_by_name("frames").try_pull_sample(Gst.SECOND)
            assert sample
            buf = sample.get_buffer()
            return buf.extract_dup(0, buf.get_size())
        finally:
            pipe.set_state(Gst.State.NULL)

    quiet, tone = encode("silence"), encode("sine")
    sent = call.ws.sent
    start = len(sent)
    packets = []
    def receive(packet):
        assert sent[-1]["op"] == 5 and sent[-1]["d"]["speaking"] == 1
        assert packet[:2] == b"\x80\x78" and int.from_bytes(packet[8:12], "big") == call.audio
        packets.append(crypto_aead_xchacha20poly1305_ietf_decrypt(
            packet[12:-4], packet[:12], packet[-4:] + bytes(20), call.rtp.key))

    call.rtp.send = receive
    stamp = call.rtp.audio_time
    await call.send_audio(quiet)
    assert not packets and len(sent) == start
    await call.send_audio(tone)
    for _ in range(8):
        await call.send_audio(quiet)
    await call.send_audio(tone)
    assert [msg["d"]["speaking"] for msg in sent[start:]] == [1, 0, 1]
    assert call.rtp.audio_time == (stamp + 11 * 960) & 0xffffffff
    assert packets[1:-1] == [media.SILENCE] * 5
    for pkt in (packets[0], packets[-1]):
        assert other.decrypt(10, davey.MediaType.audio, pkt) == tone
    await call.disable("mic")
    # Release while the initial speaking announcement is still being sent.
    announce = call.send
    async def release_during_send(op, **data):
        await announce(op, **data)
        if data.get("speaking"):
            await call.disable("mic")
    before = len(packets)
    with patch.object(call, "send", release_during_send):
        await call.send_audio(tone)
    assert not call.speaking and packets[before:] == [media.SILENCE] * 5
    print("Quiet join, speech, silence, restart and rapid PTT release passed")


async def test_desktop(parent):
    # Drive the same stream worker and control pipe with a synthetic desktop.
    # Only the portal and Discord connection are replaced.
    events, packets = [], []
    granted = asyncio.Event()
    done = asyncio.Event()
    key = secrets.token_bytes(32)
    gateway = Gateway()
    peer = voice.Call(dict(stream=False, user_id="20"))
    peer.ws = Gateway()
    viewer = davey.DaveSession(1, 20, 123, peer.identity)
    viewer.set_external_sender(gateway.external)
    played = asyncio.Event()
    loop = asyncio.get_running_loop()

    def receive_event(**event):
        events.append(event)
        if event.get("view") == 8 and event.get("frame", "").startswith("/9j/"):
            loop.call_soon_threadsafe(played.set)
        if event.get("selected"):
            granted.set()
        if "error" in event or (any(e.get("live") for e in events) and any("preview" in e for e in events)):
            done.set()

    async def run_stream(stream, reader):
        if stream.viewer:
            assert stream.identity is peer.identity and stream.target == 10
            stream.ws, stream.session = peer.ws, viewer
            stream.options.update(session_id="two", token="fixture")
            await stream.message('{"op":8,"d":{"heartbeat_interval":10000}}')
            assert peer.ws.sent[-1]["d"]["streams"] == []
            stream.rtp = media.Transport(key, 250, 251, lambda pkt: None)
            await stream.message('{"op":12,"d":{"user_id":"10","audio_ssrc":240,"video_ssrc":241}}')
            assert peer.ws.sent[-1]["d"]["241"] == 100
            assert peer.ws.wants.get("240", peer.ws.wants["any"]) == 100
            display = asyncio.create_task(stream.display())
            try:
                pos = 0
                while True:
                    for packet in packets[pos:]:
                        stream.video_packet(241, packet)
                        pos += 1
                    await asyncio.sleep(.005)
            finally:
                display.cancel()
                await asyncio.gather(display, return_exceptions=True)
                stream.stop_video()
            return
        assert stream.identity is parent.identity and stream.stream and reader is None
        stream.ws = gateway
        stream.options.update(session_id="one", token="fixture")
        await stream.message('{"op":8,"d":{"heartbeat_interval":10000}}')
        assert gateway.sent[-1]["d"]["streams"][0]["type"] == "screen"
        stream.audio, stream.video, stream.rtx = 240, 241, 242
        stream.rtp = media.Transport(key, 240, 241, packets.append)
        await stream.message(b"\0\x01\x19" + gateway.external)
        await stream.start_group(1)
        assert stream.session.channel_id == 123
        result = viewer.process_proposals(davey.ProposalsOperationType.append,
                                          gateway.proposal(gateway.sent[-1][1:]))
        assert viewer.process_commit(result.commit)
        viewer.prepare_transition(0, 1)
        await stream.message(b"\0\x02\x1e\0\0" + result.welcome)
        try:
            await stream.capture()
        finally:
            stream.stop("desktop")

    commands = asyncio.StreamReader()
    with patch.object(voice.ScreenCast, "select", return_value="videotestsrc is-live=true"), \
         patch.object(voice, "report", receive_event), patch.object(voice.Call, "run", run_stream):
        controls = asyncio.create_task(parent.controls(commands))
        try:
            commands.feed_data(b'{"desktop":"select","share":7}\n')
            await asyncio.wait_for(granted.wait(), 1)
            commands.feed_data(b'{"desktop":"start","share":7,"stream":true,"server_id":"124","user_id":"10"}\n')
            await asyncio.wait_for(done.wait(), 4)
            assert any(ev.get("live") and ev["share"] == 7 for ev in events), events[-1].keys()
            assert any(ev.get("preview") for ev in events)
            assert gateway.sent[-1]["d"]["streams"][0]["max_resolution"]["width"] == 1280
            await asyncio.sleep(.2)
            assert packets and all(p[1] & 127 == media.VP8 for p in packets)
            watch = asyncio.StreamReader()
            watch.feed_data(b'{"watch":"screen","target":"10","user_id":"20","view":8,"stream":true,"server_id":"124"}\n')
            watch.feed_eof()
            await peer.controls(watch)
            await asyncio.wait_for(played.wait(), 3)
            assert not peer.watching.pipes and not peer.watching.video_active
            await peer.stop_watch()
            assert parent.share_task and parent.session.can_encrypt
            commands.feed_data(b'{"desktop":"stop"}\n')
        finally:
            await peer.stop_watch()
            commands.feed_eof()
            await controls
            await parent.stop_share()
        assert parent.session.can_encrypt and parent.share_task is None
    print("Desktop preview, encrypted viewer playback, stop and voice continuity passed")


async def test_keyframe():
    pipe = media.video("videotestsrc is-live=true pattern=ball")
    try:
        sink = pipe.get_by_name("frames")
        # A stalled consumer must retain encoded reference frames.
        await asyncio.sleep(.25)
        assert not sink.get_property("drop")
        for i in range(15):
            sample = sink.try_pull_sample(Gst.SECOND)
            assert sample
            key = not (sample.get_buffer().extract_dup(0, 1)[0] & 1)
            if i == 0:
                assert key
            if i == 5:
                assert media.force_keyframe(pipe)
            if i > 5 and key:
                return
        raise AssertionError("Encoder ignored keyframe request")
    finally:
        pipe.set_state(Gst.State.NULL)


async def test_h264(sender, receiver):
    if not media.h264_decoder() or not Gst.ElementFactory.find("x264enc"):
        return
    source = media.start(
        "videotestsrc is-live=true ! video/x-raw,format=I420,width=640,height=360 "
        "! x264enc key-int-max=10 tune=zerolatency byte-stream=true "
        "! video/x-h264,stream-format=byte-stream,alignment=au ! appsink name=frames sync=false")
    output = media.start(
        "appsrc name=source is-live=true format=time do-timestamp=true "
        "caps=video/x-h264,stream-format=byte-stream,alignment=au "
        "! rtph264pay pt=103 ssrc=95 ! appsink name=packets sync=false")
    video = media.VideoReceiver(95, media.H264)
    try:
        for _ in range(140):
            if frame := media.pull(source.get_by_name("frames")):
                data = sender.encrypt(davey.MediaType.video, davey.Codec.h264, frame)
                output.get_by_name("source").push_buffer(Gst.Buffer.new_wrapped(data))
            while packet := media.pull(output.get_by_name("packets")):
                video.push(packet, packet[12:], False)
            if video.poll(receiver, 20):
                print("Encrypted H.264 playback passed")
                return
            await asyncio.sleep(.015)
        raise AssertionError("No H.264 frames")
    finally:
        source.set_state(Gst.State.NULL)
        output.set_state(Gst.State.NULL)
        video.stop()


async def test_mic_levels():
    async def measure(volume, gain):
        pipe = media.microphone(f"audiotestsrc is-live=true volume={volume}", gain=gain)
        try:
            meter = media.MicMeter(pipe)
            async with asyncio.timeout(3):
                while True:
                    media.pull(pipe.get_by_name("frames"))
                    reading = meter.poll()
                    if reading:
                        assert reading["sent"] == reading["rate"] == 0
                        return reading
                    await asyncio.sleep(.01)
        finally:
            pipe.set_state(Gst.State.NULL)
    quiet = await measure(0, 100)
    normal = await measure(.1, 100)
    boosted = await measure(.1, 200)
    assert quiet["peak"] == -100 and normal["peak"] == -20
    assert boosted["peak"] == -14 and boosted["rms"] > normal["rms"]
    print("Microphone silence, levels and gain passed")


async def test_platforms():
    screen = voice.ScreenCast()
    with patch.dict(os.environ, {"XDG_SESSION_TYPE": "x11", "DISPLAY": ":123", "WAYLAND_DISPLAY": ""}):
        assert (await screen.select()).startswith("ximagesrc ")
    with patch.object(sys, "platform", "win32"):
        assert (await screen.select()).startswith("d3d11screencapturesrc ")
        assert media.camera_source("default").startswith("mfvideosrc ")
        assert media.Playback().sink == "wasapi2sink"
        with patch.object(media, "start", lambda description: description):
            assert media.microphone().startswith("wasapi2src ")
    await screen.close()


async def test():
    Gst.init(None)
    await test_platforms()
    await test_mic_levels()
    await test_keyframe()
    loop = asyncio.get_running_loop()
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.setblocking(False)
    server.bind(("127.0.0.1", 0))
    call = voice.Call(dict(stream=False, server_id="1", channel_id="123", user_id="10",
                           token="fixture", session_id="test"))
    gateway = call.ws = Gateway()
    await call.message(json.dumps(dict(op=8, d=dict(heartbeat_interval=10000))))
    assert gateway.sent[-1]["d"]["max_dave_protocol_version"] == 1
    ready = asyncio.create_task(call.ready(dict(modes=[media.MODE], ip="127.0.0.1",
        port=server.getsockname()[1], ssrc=44, streams=[dict(type="video", ssrc=60, rtx_ssrc=61)])))
    request, addr = await loop.sock_recvfrom(server, 100)
    assert request == struct.pack(">HHI66x", 1, 70, 44)
    await loop.sock_sendto(server, struct.pack(">HHI64sH", 2, 70, 44, b"127.0.0.1", addr[1]), addr)
    await ready
    assert gateway.sent[-1]["d"]["data"]["port"] == addr[1]
    await call.message(b"\0\x01\x19" + gateway.external)
    key = secrets.token_bytes(32)
    await call.message(json.dumps(dict(op=4, d=dict(mode=media.MODE, secret_key=list(key),
                                                    dave_protocol_version=1))))
    assert gateway.sent[-2][0] == 26 and not gateway.wants
    assert gateway.sent[-1] == dict(op=5, d=dict(speaking=0, delay=0, ssrc=44))
    other = davey.DaveSession(1, 20, 123)
    other.set_external_sender(gateway.external)
    await call.message(b"\0\x02\x1b\0" + gateway.proposal(other.get_serialized_key_package()))
    bundle = gateway.sent[-1]
    assert bundle[0] == 28
    # Commit and welcome are concatenated MLS messages. Use a second run to
    # access the separate buffers from the library without parsing MLS by hand.
    other = davey.DaveSession(1, 20, 123)
    other.set_external_sender(gateway.external)
    await call.start_group(1)
    result = other.process_proposals(davey.ProposalsOperationType.append, gateway.proposal(gateway.sent[-1][1:]))
    assert other.process_commit(result.commit)
    other.prepare_transition(0, 1)
    await call.message(b"\0\x03\x1e\0\x01" + result.welcome)
    assert gateway.sent[-1]["op"] == 23 and not call.session.can_encrypt
    await call.message('{"op":22,"d":{"transition_id":1},"seq":4}')
    assert call.session.can_encrypt and call.seq == 4

    await test_two_way_voice(call, other, server, addr)
    await test_quiet_join(call, other)

    packets = []
    call.rtp.send = packets.append
    call.camera = "/dev/video99999"
    call.muted = False
    audio = media.microphone
    events = []
    with patch.object(media, "microphone", lambda **opts: audio("audiotestsrc is-live=true", **opts)), \
         patch.object(media, "camera_source", lambda _: "videotestsrc is-live=true"), \
         patch.object(voice, "report", lambda **ev: events.append(ev)):
        capture = asyncio.create_task(call.capture())
        try:
            for i in range(120):
                await asyncio.sleep(.025)
                if capture.done():
                    capture.result()
                if len(packets) > 40 and packets[-1][1] & 128 and any("preview" in ev for ev in events):
                    break
        finally:
            capture.cancel()
            await asyncio.gather(capture, return_exceptions=True)
            call.stop("camera")
            call.stop("mic")
    assert any("preview" in ev for ev in events)
    assert {5, 12}.issubset({msg["op"] for msg in gateway.sent if isinstance(msg, dict)})
    # Return synthetic audio from peer 20 through the UDP listener, decrypt it
    # and assert that the real jitter buffer and decoder output PCM, silently.
    player = call.playback = media.Playback("appsink name=pcm sync=false")
    await call.message('{"op":5,"d":{"user_id":"20","ssrc":88}}')
    incoming = asyncio.create_task(call.receive())
    screens = []
    output = patch.object(voice, "report", lambda **event: screens.append(event))
    output.start()
    display = asyncio.create_task(call.display())
    await call.message('{"op":12,"d":{"user_id":"20","audio_ssrc":88,"streams":[{"ssrc":90,"rtx_ssrc":91}]}}')
    assert screens[-1]["camera_user"] == "20"
    commands = asyncio.StreamReader()
    commands.feed_data(b'{"watch":"camera","target":"20","view":5}\n')
    commands.feed_eof()
    await call.controls(commands)
    assert gateway.sent[-1]["op"] == 15 and gateway.sent[-1]["d"]["90"] == 100
    assert packets.pop()[1] == 206  # request the first keyframe
    # Lose a fragment of the first keyframe, then request its retransmission.
    missing = []
    def lossy_send(packet):
        if not missing and packet[1] & 127 == media.VP8 and not (remote.unpack(packet)[0] & 16):
            missing.append(packet)
        else:
            server.sendto(packet, addr)

    remote = media.Transport(key, 88, 90, lossy_send, rtx=91)
    audio_count = video_count = 0
    parts = []
    try:
        for pkt in packets:
            if pkt[1] & 127 == media.OPUS:
                frame = other.decrypt(10, davey.MediaType.audio, call.rtp.unpack_audio(pkt))
                remote.opus(other, frame)
                audio_count += 1
            else:
                assert int.from_bytes(pkt[8:12], "big") == 60
                chunk = call.rtp.unpack(pkt)
                assert chunk[0] == (128 if parts else 144)
                parts.append(chunk[4:])
                if pkt[1] & 128:
                    clear = other.decrypt(10, davey.MediaType.video, b"".join(parts))
                    assert clear
                    await remote.vp8(other, clear, video_count * 3000)
                    if video_count == 0:
                        assert missing
                        feedback = []
                        listener = media.Transport(key, 44, 60, feedback.append)
                        listener.seal(struct.pack(">BBHI", 129, 205, 3, 44),
                                      struct.pack(">I", 90) + missing[0][2:4] + bytes(2))
                        assert not remote.feedback(feedback.pop())
                        listener.request_keyframe(90)
                        assert remote.feedback(feedback.pop())
                    parts.clear()
                    video_count += 1
        assert audio_count and video_count and not parts
        for _ in range(100):
            await asyncio.sleep(.01)
            if incoming.done():
                incoming.result()
            if 88 in player.pipes and media.pull(player.pipes[88].get_by_name("pcm")):
                break
        else:
            raise AssertionError("No decoded audio")
        assert not player.pipes[88].get_bus().pop_filtered(Gst.MessageType.ERROR)
        for _ in range(100):
            if any(ev.get("view") == 5 and ev.get("frame", "").startswith("/9j/") for ev in screens):
                break
            if display.done():
                display.result()
            await asyncio.sleep(.02)
        else:
            raise AssertionError(("No decoded webcam", [list(ev) for ev in screens]))
        before_disconnect = len(screens)
        await call.message('{"op":13,"d":{"user_id":"20"}}')
        assert not player.pipes and call.receiver is None
        # A frame already dispatched to the display thread can finish after disconnect.
        assert any(ev.get("camera_user") == "20" and ev.get("available") is False
                   for ev in screens[before_disconnect:])
        await test_h264(other, call.session)
        await test_desktop(call)
        print(f"Decrypted {audio_count} Opus and {video_count} VP8 frames with a repaired keyframe")
    finally:
        incoming.cancel()
        display.cancel()
        await asyncio.gather(incoming, display, return_exceptions=True)
        output.stop()
        await call.stop_watch()
        player.stop()
        call.udp.close()
        server.close()


if __name__ == "__main__":
    asyncio.run(asyncio.wait_for(test(), 20))
