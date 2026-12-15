"""One Discord voice v8 connection. The GTK client owns the worker's lifetime."""
import asyncio
import base64
from collections import Counter
import json
import os
import threading
import socket
import struct
import sys
import time


output_lock = threading.Lock()


def report(**event):
    with output_lock:
        print(json.dumps(event, separators=(",", ":")), flush=True)


try:
    import davey
    import websockets
    from screencast import ScreenCast, ScreenError
    import voice_media as media
    from voice_media import Gst
except ImportError as exc:
    report(error=f"Missing voice dependency {exc.name}. See README.")
    sys.exit(1)


class VoiceError(Exception):
    pass


async def discover(udp, ssrc):
    loop = asyncio.get_running_loop()
    request = struct.pack(">HHI66x", 1, 70, ssrc)
    for _ in range(3):
        await loop.sock_sendall(udp, request)
        try:
            response = await asyncio.wait_for(loop.sock_recv(udp, 128), 2)
        except asyncio.TimeoutError:
            continue
        if len(response) == 74 and response[:8] == struct.pack(">HHI", 2, 70, ssrc):
            return response[8:72].split(b"\0")[0].decode("ascii"), int.from_bytes(response[72:], "big")
    raise VoiceError("Voice UDP discovery timed out")


class Call:
    def __init__(self, options, identity=None, source=None):
        self.options = options
        self.stream = options["stream"]
        self.viewer = self.stream and "view" in options
        self.view = options.get("view")
        self.target = int(options["target"]) if self.viewer else None
        self.layers = {}
        self.video_sources = {}
        self.receiver = self.watch_task = self.watching = None
        # One ephemeral DAVE identity, independent media groups and sockets.
        self.identity = identity or davey.generate_p256_keypair()
        self.source = source
        self.share_task = self.share_options = None
        self.seq = -1
        self.interval = None
        self.awaiting_ack = False
        self.ws = self.udp = self.rtp = self.session = None
        self.external = None
        self.users = {}
        self.audio_counts = Counter()
        self.input_device = self.meter = None
        self.input_gain = 100
        self.playback = media.Playback()
        self.output_failed = False
        self.muted = True
        self.deaf = False
        self.camera = None
        self.pipes = {}
        self.speaking = self.video_active = self.live = False
        self.silence_frames = 0
        self.last_key_request = 0
        self.next_refresh = 0
        self.video_clock = 0

    def emit(self, **event):
        if self.viewer:
            event["view"] = self.view
        elif self.stream:
            event["share"] = self.options["share"]
        report(**event)

    async def send(self, op, **data):
        await self.ws.send(json.dumps({"op": op, "d": data}))

    async def heartbeat(self):
        while True:
            await asyncio.sleep(self.interval)
            if self.awaiting_ack:
                raise VoiceError("Voice heartbeat timed out")
            self.awaiting_ack = True
            await self.send(3, t=int(time.time() * 1000), seq_ack=self.seq)

    async def keep_udp_open(self):
        # A voice channel can stay empty or muted for minutes after discovery.
        seq = 0
        while True:
            await asyncio.sleep(5)
            self.udp.send(struct.pack(">II", 0x1337CAFE, seq))
            seq = (seq + 1) & 0xffffffff

    async def audio_stats(self):
        """Opt-in, aggregate counters only. Never log media, identities or session data."""
        cache = os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
        path = os.path.join(cache, "pisschord", "voice-stats.log")
        try:
            os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
            with open(path, "w", encoding="ascii") as log:
                active_seconds = 0
                while active_seconds < 60:
                    await asyncio.sleep(1)
                    if not self.session.can_encrypt and not active_seconds and not self.audio_counts:
                        continue
                    active_seconds += 1
                    stats = dict(self.audio_counts, muted=self.muted, deaf=self.deaf,
                                 encrypted=self.session.can_encrypt, speakers=len(self.users),
                                 outputs=len(self.playback.pipes), failed=self.output_failed)
                    stats["rendered"] = sum(
                        pipe.iterate_sinks().next()[1].get_property("stats").get_value("rendered")
                        for pipe in self.playback.pipes.values())
                    print(json.dumps(stats), file=log, flush=True)
        except Exception:
            print("[voice] Audio counters unavailable", file=sys.stderr)

    async def ready(self, d):
        if media.MODE not in d["modes"]:
            raise VoiceError("Unsupported voice transport")
        self.audio = d["ssrc"]
        stream = next((s for s in d.get("streams", []) if s.get("type") == "video"), {})
        self.video = stream.get("ssrc") or self.audio + 1
        self.rtx = stream.get("rtx_ssrc") or self.audio + 2
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.setblocking(False)
        self.udp.connect((d["ip"], d["port"]))
        self.emit(status="Discovering voice UDP address…")
        ip, port = await discover(self.udp, self.audio)
        codecs = [dict(name="opus", type="audio", priority=1000, payload_type=media.OPUS),
                  dict(name="VP8", type="video", priority=1000, encode=not self.viewer,
                       decode=True, payload_type=media.VP8, rtx_payload_type=media.VP8 + 1)]
        if media.h264_decoder():
            codecs.append(dict(name="H264", type="video", priority=2000, encode=False,
                               decode=True, payload_type=media.H264, rtx_payload_type=media.H264 + 1))
        await self.send(1, protocol="udp", data=dict(address=ip, port=port, mode=media.MODE), codecs=codecs)

    async def start_group(self, version):
        if not 0 < version <= davey.DAVE_PROTOCOL_VERSION:
            raise VoiceError("Discord did not negotiate supported call encryption")
        # Stream media sessions use the snowflake immediately before the
        # assigned RTC server ID. The voice channel ID is only for voice.
        group = int(self.options["server_id"]) - 1 if self.stream else int(self.options["channel_id"])
        self.session = davey.DaveSession(version, int(self.options["user_id"]), group, self.identity)
        if self.external:
            self.session.set_external_sender(self.external)
        await self.ws.send(bytes([26]) + self.session.get_serialized_key_package())

    async def prepare(self, tid, version):
        if not version:
            raise VoiceError("Discord requested an unencrypted call")
        self.session.prepare_transition(tid, version)
        if tid:
            await self.send(23, transition_id=tid)

    async def binary(self, packet):
        self.seq, op = struct.unpack_from(">HB", packet)
        body = packet[3:]
        if op == 25:
            self.external = body
            if self.session:
                self.session.set_external_sender(body)
        elif op == 27:
            action = (davey.ProposalsOperationType.append, davey.ProposalsOperationType.revoke)[body[0]]
            result = self.session.process_proposals(action, body[1:])
            if result:
                await self.ws.send(bytes([28]) + result.commit + (result.welcome or b""))
        elif op in (29, 30):
            tid = int.from_bytes(body[:2], "big")
            try:
                if op == 29:
                    if not self.session.process_commit(body[2:]):
                        return
                else:
                    self.session.process_welcome(body[2:])
                await self.prepare(tid, self.session.protocol_version)
            except (ValueError, RuntimeError):
                await self.send(31, transition_id=tid)
                await self.start_group(self.session.protocol_version)

    async def message(self, raw):
        if isinstance(raw, bytes):
            await self.binary(raw)
            return
        msg = json.loads(raw)
        self.seq = msg.get("seq", self.seq)
        op, d = msg["op"], msg.get("d")
        if op == 8:
            self.interval = d["heartbeat_interval"] / 1000
            opts = self.options
            await self.send(0, server_id=opts["server_id"], user_id=opts["user_id"],
                            session_id=opts["session_id"], token=opts["token"],
                            max_dave_protocol_version=davey.DAVE_PROTOCOL_VERSION,
                            video=True, streams=[] if self.viewer else [
                                dict(type="screen" if self.stream else "video", rid="100", quality=100)])
        elif op == 2:
            await self.ready(d)
        elif op == 4:
            if d["mode"] != media.MODE or len(d["secret_key"]) != 32:
                raise VoiceError("Voice transport negotiation failed")
            await self.start_group(d.get("dave_protocol_version", 0))
            self.rtp = media.Transport(bytes(d["secret_key"]), self.audio, self.video, self.udp.send, self.rtx)
            if not self.stream:
                # Register the audio SSRC even if we join muted or wait for a peer.
                await self.send(5, speaking=0, delay=0, ssrc=self.audio)
            self.emit(ready=True)
            if self.viewer or self.video_sources:
                await self.subscribe()
        elif op == 6:
            self.awaiting_ack = False
        elif op in (5, 12) and "user_id" in d:
            ssrc = d.get("audio_ssrc") or d.get("ssrc")
            if ssrc:
                self.users[ssrc] = int(d["user_id"])
            if op == 12 and (not self.stream or self.viewer):
                await self.remote_video(int(d["user_id"]), d)
        elif op == 13:
            await self.remote_video(int(d["user_id"]), {})
            if self.viewer and int(d["user_id"]) == self.target:
                self.emit(error="Screen share ended")
            for ssrc, uid in list(self.users.items()):
                if uid == int(d["user_id"]):
                    self.playback.stop(ssrc)
                    del self.users[ssrc]
        elif op == 21:
            await self.prepare(d["transition_id"], d["protocol_version"])
        elif op == 22:
            self.session.execute_transition(d["transition_id"])
        elif op == 24 and d["epoch"] == 1:
            await self.start_group(d["protocol_version"])

    def stop_video(self):
        if self.receiver:
            self.receiver.stop()
            self.receiver = None

    async def remote_video(self, uid, data):
        if uid == int(self.options["user_id"]):
            return
        # Request a single simulcast layer for the viewer. Interleaving
        # independent layers would continually reset the decoder.
        streams = [s for s in data.get("streams", []) if s.get("ssrc")]
        layers = {}
        if streams:
            best = max(streams, key=lambda s: (s.get("active", True), s.get("quality", 0)))
            layers[best["ssrc"]] = best.get("rtx_ssrc")
        if not data.get("streams") and data.get("video_ssrc"):
            layers[data["video_ssrc"]] = data.get("rtx_ssrc")
        sources = {s["ssrc"] for s in streams} or set(layers)
        if layers == self.layers.get(uid, {}) and sources == self.video_sources.get(uid, set()):
            return
        if layers:
            self.layers[uid] = layers
            self.video_sources[uid] = sources
        else:
            self.layers.pop(uid, None)
            self.video_sources.pop(uid, None)
        if not self.stream:
            self.emit(camera_user=str(uid), available=bool(layers))
        if self.rtp:
            if self.target == uid and self.receiver and self.receiver.ssrc not in layers:
                self.stop_video()
            await self.subscribe(refresh=self.target == uid)

    async def subscribe(self, refresh=True):
        # Opcode 15 covers audio too. Keep the default open for every
        # speaker, including users whose Speaking event hasn't arrived.
        wanted = self.layers.get(self.target, {})
        quality = {str(ssrc): 100 if ssrc in wanted else 0
                   for sources in self.video_sources.values() for ssrc in sources}
        await self.send(15, any=100, pixelCounts={str(ssrc): 960 * 540 for ssrc in wanted}, **quality)
        if not refresh:
            return
        self.next_refresh = time.monotonic() + 2
        for ssrc in wanted:
            self.rtp.request_keyframe(ssrc)

    def video_packet(self, ssrc, packet):
        layers = self.layers.get(self.target, {})
        pt = packet[1] & 127
        rtx = pt in (media.VP8 + 1, media.H264 + 1)
        if rtx:
            ssrc = next((primary for primary, repair in layers.items() if repair == ssrc), None)
            pt -= 1
        if ssrc not in layers or pt not in (media.VP8, media.H264):
            return
        payload = self.rtp.unpack(packet)
        if not payload or (rtx and len(payload) < 3):
            return
        if self.receiver and (self.receiver.ssrc != ssrc or self.receiver.pt != pt):
            if rtx:
                return
            self.stop_video()
        if not self.receiver:
            self.receiver = media.VideoReceiver(ssrc, pt)
        self.receiver.push(packet, payload, rtx)

    def video_error(self):
        self.stop_video()
        self.target = None
        self.emit(view=self.view, error="Video decoder unavailable")

    async def display(self):
        while True:
            await asyncio.sleep(.01 if self.target is not None else .1)
            if self.target is not None and time.monotonic() >= self.next_refresh:
                for ssrc in self.layers.get(self.target, {}):
                    self.rtp.request_keyframe(ssrc)
                self.next_refresh = time.monotonic() + 2
            if not self.receiver:
                continue
            try:
                frame = self.receiver.poll(self.session, self.target)
            except Exception:
                self.video_error()
                continue
            if frame:
                self.next_refresh = time.monotonic() + 2
                # A slow GTK reader must not block UDP or heartbeats.
                await asyncio.to_thread(report, view=self.view, frame=base64.b64encode(frame).decode("ascii"))

    async def receive(self):
        loop = asyncio.get_running_loop()
        while True:
            packet = await loop.sock_recv(self.udp, 65535)
            if len(packet) < 12:
                continue
            if packet[1] in (205, 206):
                if self.video_active and self.rtp.feedback(packet):
                    pipe = self.pipes.get("desktop" if self.stream else "camera")
                    if pipe and time.monotonic() - self.last_key_request > .3:
                        self.last_key_request = time.monotonic()
                        media.force_keyframe(pipe)
                continue
            if self.stream and not self.viewer:
                continue
            ssrc = int.from_bytes(packet[8:12], "big")
            if packet[1] & 127 != media.OPUS:
                if self.target is not None:
                    try:
                        self.video_packet(ssrc, packet)
                    except Exception:
                        self.video_error()
                continue
            self.audio_counts["incoming"] += 1
            if self.deaf or self.output_failed or ssrc not in self.users:
                self.audio_counts["ignored"] += 1
                continue
            if self.viewer and self.users[ssrc] != self.target:
                continue
            frame = self.rtp.unpack_audio(packet)
            if not frame or frame == media.SILENCE:
                self.audio_counts["silence" if frame else "transport_error"] += 1
                continue
            try:
                opus = self.session.decrypt(self.users[ssrc], davey.MediaType.audio, frame)
            except (ValueError, RuntimeError):
                self.audio_counts["decrypt_error"] += 1
                continue  # lost/out-of-order frames during group changes
            self.audio_counts["decrypted"] += 1
            try:
                self.playback.push(ssrc, packet, opus)
            except Exception:
                self.output_failed = True
                self.emit(warning="Audio output unavailable")

    def stop(self, kind):
        if kind in self.pipes:
            self.pipes.pop(kind).set_state(Gst.State.NULL)

    async def send_audio(self, frame):
        # Keep the device open through digital silence. Announce each new
        # talkspurt before its first packet, including after a quiet join.
        if frame in media.SILENT_FRAMES:
            if not self.speaking:
                self.rtp.advance_audio()
                return
            self.rtp.opus(self.session, media.SILENCE)
            self.silence_frames += 1
            if self.silence_frames == 5:
                self.speaking = False
                await self.send(5, speaking=0, delay=0, ssrc=self.audio)
            return
        self.silence_frames = 0
        if not self.speaking:
            self.speaking = True
            await self.send(5, speaking=1, delay=0, ssrc=self.audio)
            # PTT release can stop this talkspurt while the WebSocket yields.
            if not self.speaking:
                return
        self.rtp.opus(self.session, frame)
        self.audio_counts["outgoing"] += 1
        self.audio_counts["opus_bytes"] += len(frame)

    async def disable(self, kind):
        self.stop(kind)
        if kind == "mic" and self.speaking:
            self.speaking = False
            if self.session.can_encrypt:
                for _ in range(5 - self.silence_frames):
                    self.rtp.opus(self.session, media.SILENCE)
            await self.send(5, speaking=0, delay=0, ssrc=self.audio)
        elif kind != "mic" and self.video_active:
            self.video_active = False
            await self.send(12, audio_ssrc=self.audio, video_ssrc=0, rtx_ssrc=0, streams=[])

    async def share_desktop(self, share):
        screen = ScreenCast()
        tasks = []
        try:
            source = await screen.select()
            if screen.closed.is_set():
                raise ScreenError("Screen selection cancelled")
            report(share=share, selected=True)
            closed = asyncio.create_task(screen.closed.wait())
            tasks.append(closed)
            done, _ = await asyncio.wait([closed, self.share_options], timeout=20,
                                         return_when=asyncio.FIRST_COMPLETED)
            if closed in done:
                raise ScreenError("Screen sharing stopped")
            if not done:
                raise ScreenError("No stream allocation. Check Video permission.")
            stream = Call(self.share_options.result(), self.identity, source)
            session = asyncio.create_task(stream.run(None))
            tasks.append(session)
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            if session in done:
                session.result()
            raise ScreenError("Screen sharing stopped")
        except (ScreenError, VoiceError) as exc:
            report(share=share, error=str(exc))
        except websockets.ConnectionClosed as exc:
            report(share=share, error=f"Stream disconnected ({exc.code})")
        except Exception as exc:
            report(share=share, error=f"Screen sharing failed ({type(exc).__name__})")
        finally:
            for task in tasks:
                task.cancel()
            try:
                await asyncio.gather(*tasks, return_exceptions=True)
            finally:
                await screen.close()

    async def stop_share(self):
        if self.share_task:
            self.share_task.cancel()
            await asyncio.gather(self.share_task, return_exceptions=True)
            self.share_task = self.share_options = None

    async def watch_stream(self, stream):
        try:
            await stream.run(None)
        except asyncio.CancelledError:
            raise
        except Exception:
            stream.emit(error="Could not play this screen share")

    async def stop_watch(self):
        if self.watch_task:
            self.watch_task.cancel()
            await asyncio.gather(self.watch_task, return_exceptions=True)
            self.watch_task = self.watching = None
        self.stop_video()
        self.target = self.view = None

    async def controls(self, reader):
        while line := await reader.readline():
            opts = json.loads(line)
            if "watch" in opts:
                await self.stop_watch()
                if opts["watch"] == "screen":
                    self.watching = Call(opts, self.identity)
                    self.watching.deaf = self.deaf
                    self.watch_task = asyncio.create_task(self.watch_stream(self.watching))
                elif opts["watch"] == "camera":
                    self.target = int(opts["target"])
                    self.view = opts["view"]
                await self.subscribe()
                continue
            if "desktop" in opts:
                if opts["desktop"] == "select":
                    await self.stop_share()
                    self.share_options = asyncio.get_running_loop().create_future()
                    self.share_task = asyncio.create_task(self.share_desktop(opts["share"]))
                elif opts["desktop"] == "stop":
                    await self.stop_share()
                elif opts["desktop"] == "start" and self.share_options and not self.share_options.done():
                    self.share_options.set_result(opts)
                continue
            device = opts.get("input_device") or None
            if device != self.input_device:
                await self.disable("mic")
                self.input_device = device
            self.input_gain = max(1, min(400, int(opts.get("input_gain", 100))))
            if "mic" in self.pipes:
                self.pipes["mic"].get_by_name("gain").set_property("volume", self.input_gain / 100)
            self.muted = opts["muted"]
            self.deaf = opts["deaf"]
            if self.watching:
                self.watching.deaf = self.deaf
                if self.deaf:
                    self.watching.playback.stop()
            if self.deaf:
                self.playback.stop()
            if self.muted or self.deaf:
                await self.disable("mic")
            if self.camera != opts["camera"]:
                await self.disable("camera")
                self.camera = opts["camera"]

    async def capture(self):
        reported = None
        started = time.monotonic()
        has_preview = False
        kind = "desktop" if self.stream else "camera"
        width, height = (1280, 720) if self.stream else (640, 480)
        while True:
            active = self.session.can_encrypt
            if reported != active:
                if not self.stream:
                    self.emit(encrypted=active)
                reported = active
            if not active and self.video_active:
                self.live = self.video_active = False
                if self.stream:
                    self.emit(live=False)
            if not active and ("mic" in self.pipes or self.speaking):
                await self.disable("mic")
            wanted = {"mic": active and not self.stream and not self.muted and not self.deaf,
                      kind: self.stream or self.camera}
            for name, enabled in wanted.items():
                if not enabled:
                    continue
                try:
                    if name not in self.pipes:
                        if name == "mic":
                            self.pipes[name] = media.microphone(device=self.input_device, gain=self.input_gain)
                            self.meter = media.MicMeter(self.pipes[name], self.audio_counts["outgoing"])
                        else:
                            src = self.source if self.stream else media.camera_source(self.camera)
                            self.pipes[name] = media.video(src, width, height)
                            self.video_clock = time.monotonic_ns()
                    pipe = self.pipes[name]
                    if name == "mic":
                        reading = self.meter.poll(self.audio_counts["outgoing"])
                        if reading:
                            self.emit(mic=reading)
                    elif pipe.get_bus().pop_filtered(Gst.MessageType.ERROR | Gst.MessageType.EOS):
                        raise RuntimeError("Device stopped")
                    if name != "mic":
                        preview = media.pull(pipe.get_by_name("preview"))
                        if self.stream and not has_preview and not preview and time.monotonic() - started > 8:
                            raise RuntimeError("No desktop video frames")
                        if preview:
                            if self.stream and not has_preview and not active:
                                self.emit(live=False)
                            has_preview = True
                            self.emit(preview=base64.b64encode(preview).decode("ascii"))
                    if name == "mic":
                        frame = media.pull(pipe.get_by_name("frames"))
                    else:
                        sample = pipe.get_by_name("frames").try_pull_sample(0)
                        if not sample:
                            continue
                        buf = sample.get_buffer()
                        frame = buf.extract_dup(0, buf.get_size())
                        pts = self.video_clock + buf.pts if buf.pts != Gst.CLOCK_TIME_NONE else time.monotonic_ns()
                except Exception as exc:
                    print(f"[voice] {name} capture failed: {exc}", file=sys.stderr)
                    await self.disable(name)
                    if name == "desktop":
                        raise VoiceError("Desktop capture unavailable")
                    if name == "mic":
                        self.muted = True
                    else:
                        self.camera = None
                    self.emit(failed=name)
                    continue
                if not frame or not active:
                    continue
                if name == "mic":
                    await self.send_audio(frame)
                else:
                    if not self.video_active:
                        # Viewers joining an existing preview need a decodable first VP8 frame.
                        if frame[0] & 1:
                            continue
                        stream = dict(type="video", rid="100", quality=100, active=True,
                                      ssrc=self.video, rtx_ssrc=self.rtx, max_bitrate=1200000,
                                      max_framerate=30,
                                      max_resolution=dict(type="fixed", width=width, height=height))
                        await self.send(12, audio_ssrc=self.audio, video_ssrc=self.video,
                                        rtx_ssrc=self.rtx, streams=[stream])
                        self.video_active = True
                    await self.rtp.vp8(self.session, frame, pts * 9 // 100000)
                    if self.stream and not self.live:
                        self.live = True
                        self.emit(live=True)
            await asyncio.sleep(.008)

    async def listen(self):
        while True:
            await self.message(await self.ws.recv())

    async def run(self, reader):
        ep = self.options["endpoint"].removeprefix("wss://").rstrip("/")
        async with websockets.connect(f"wss://{ep}/?v=8", open_timeout=10, close_timeout=1) as ws:
            self.ws = ws
            tasks = []
            stats_task = None
            try:
                async with asyncio.timeout(16):
                    while not self.interval:
                        await self.message(await ws.recv())
                    tasks.append(asyncio.create_task(self.heartbeat()))
                    while not self.rtp:
                        await self.message(await ws.recv())
                if reader is not None:
                    tasks.append(asyncio.create_task(self.controls(reader)))
                    if os.environ.get("VDC_AUDIO_STATS", os.environ.get("PISSCHORD_AUDIO_STATS")) == "1":
                        stats_task = asyncio.create_task(self.audio_stats())
                if not self.viewer:
                    tasks.append(asyncio.create_task(self.capture()))
                if not self.stream or self.viewer:
                    tasks.append(asyncio.create_task(self.display()))
                for coro in (self.listen(), self.receive(), self.keep_udp_open()):
                    tasks.append(asyncio.create_task(coro))
                done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
                for task in done:
                    task.result()
            finally:
                if stats_task is not None:
                    tasks.append(stats_task)
                for task in tasks:
                    task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)
                await self.stop_share()
                await self.stop_watch()
                for name in list(self.pipes):
                    self.stop(name)
                self.playback.stop()
                if self.udp:
                    self.udp.close()


async def audio_tools(options, reader):
    """Local-only mode. Listing devices never opens a capture pipeline."""
    if not options.get("test"):
        report(devices=await asyncio.to_thread(media.microphones))
        return
    pipe = command = None
    try:
        pipe = media.microphone(device=options.get("input_device"), gain=options.get("input_gain", 100))
        meter = media.MicMeter(pipe)
        sink = pipe.get_by_name("frames")
        command = asyncio.create_task(reader.readline())
        end = time.monotonic() + 15
        while time.monotonic() < end:
            if command.done():
                line = command.result()
                if not line:
                    return
                gain = max(1, min(400, int(json.loads(line)["input_gain"])))
                pipe.get_by_name("gain").set_property("volume", gain / 100)
                command = asyncio.create_task(reader.readline())
            reading = meter.poll()
            if reading:
                report(mic=reading)
            media.pull(sink)
            await asyncio.sleep(.01)
        report(finished=True)
    except Exception:
        report(error="No microphone samples. Check the device and microphone permissions.")
    finally:
        if command is not None:
            command.cancel()
            await asyncio.gather(command, return_exceptions=True)
        if pipe:
            pipe.set_state(Gst.State.NULL)


async def main():
    reader = asyncio.StreamReader()
    loop = asyncio.get_running_loop()
    if sys.platform == "win32":
        # Gio passes a synchronous Windows pipe, not an overlapped asyncio handle.
        def read_commands():
            try:
                while data := os.read(sys.stdin.fileno(), 4096):
                    loop.call_soon_threadsafe(reader.feed_data, data)
            finally:
                if not loop.is_closed():
                    loop.call_soon_threadsafe(reader.feed_eof)
        threading.Thread(target=read_commands, daemon=True).start()
    else:
        await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    options = json.loads(await reader.readline())
    Gst.init(None)
    if options.get("audio_tools"):
        await audio_tools(options, reader)
    else:
        await Call(options).run(reader)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except VoiceError as exc:
        report(error=str(exc))
    except websockets.ConnectionClosed as exc:
        report(error=f"Voice server disconnected ({exc.code})")
    except TimeoutError:
        report(error="Voice connection timed out")
    except Exception as exc:
        # Session data and raw WebSocket messages must never enter diagnostics.
        report(error=f"Voice connection failed ({type(exc).__name__})")
