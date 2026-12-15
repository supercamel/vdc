"""GStreamer frames and Discord RTP. Only complete encoded frames go through DAVE."""
import asyncio
from collections import deque
import re
import secrets
import struct
import sys
import time

import davey
import gi
from nacl import bindings, exceptions

gi.require_version("Gst", "1.0")
gi.require_version("GstApp", "1.0")
gi.require_version("GstVideo", "1.0")
from gi.repository import Gst, GstApp, GstVideo

MODE = "aead_xchacha20_poly1305_rtpsize"
OPUS, VP8, H264 = 120, 101, 103
SILENCE = b"\xf8\xff\xfe"
# GStreamer's stereo encoder sets the stereo bit on the same empty Opus frame.
SILENT_FRAMES = (SILENCE, b"\xfc\xff\xfe")


class Transport:
    def __init__(self, key, audio, video, send, rtx=None):
        self.key = key
        self.audio, self.video = audio, video
        self.send = send
        self.counter = 0
        self.seq = {pt: secrets.randbits(16) for pt in (OPUS, VP8, VP8 + 1)}
        self.rtx = rtx
        self.recent = deque(maxlen=256)
        self.picture = secrets.randbits(15)
        self.audio_time = secrets.randbits(32)

    def packet(self, pt, timestamp, payload, marker=False):
        seq = self.seq[pt]
        self.seq[pt] = (seq + 1) & 0xffff
        repair = pt == VP8 + 1
        ssrc = self.audio if pt == OPUS else (self.rtx if repair else self.video)
        header = struct.pack(">BBHII", 0x80 if pt == OPUS else 0x90,
                             pt | (0x80 if marker else 0), seq, timestamp & 0xffffffff, ssrc)
        if pt == VP8 and self.rtx:
            self.recent.append((time.monotonic(), seq, timestamp, payload, marker))
        if pt != OPUS:
            # One-byte RTP extensions: playout delay (0–150 ms) and RID 100.
            header += b"\xbe\xde\x00\x02"
            payload = b"\x62\x00\x00\x0f" + (b"\xc2" if repair else b"\xb2") + b"100" + payload
        self.seal(header, payload)

    def seal(self, header, payload):
        suffix = self.counter.to_bytes(4, "big")
        self.counter += 1
        body = bindings.crypto_aead_xchacha20poly1305_ietf_encrypt(
            payload, header, suffix + bytes(20), self.key)
        self.send(header + body + suffix)

    def opus(self, session, frame):
        self.packet(OPUS, self.audio_time, session.encrypt_opus(frame))
        self.advance_audio()

    def advance_audio(self):
        self.audio_time = (self.audio_time + 960) & 0xffffffff

    async def vp8(self, session, frame, stamp):
        encrypted = session.encrypt(davey.MediaType.video, davey.Codec.vp8, frame)
        self.picture = (self.picture + 1) & 0x7fff
        for pos in range(0, len(encrypted), 1120):
            if pos and pos % 3360 == 0:
                await asyncio.sleep(.001)
            chunk = encrypted[pos:pos + 1120]
            descriptor = struct.pack(">BBH", 0x90 if pos == 0 else 0x80, 0x80, 0x8000 | self.picture)
            self.packet(VP8, stamp, descriptor + chunk, pos + len(chunk) == len(encrypted))

    def request_keyframe(self, ssrc):
        self.seal(struct.pack(">BBHI", 0x81, 206, 2, self.audio), struct.pack(">I", ssrc))

    def feedback(self, packet):
        """Repair recent losses. Return true when a fresh keyframe is needed."""
        if len(packet) < 32 or packet[0] >> 6 != 2:
            return False
        try:
            body = bindings.crypto_aead_xchacha20poly1305_ietf_decrypt(
                packet[8:-4], packet[:8], packet[-4:] + bytes(20), self.key)
        except exceptions.CryptoError:
            return False
        if len(body) < 4 or int.from_bytes(body[:4], "big") not in (0, self.video):
            return False
        fmt = packet[0] & 31
        if packet[1] == 206:
            return fmt in (1, 4)  # PLI or FIR
        if packet[1] != 205 or fmt != 1 or not self.rtx:
            return False
        missing = set()
        for i in range(4, min(len(body) - 3, 36), 4):
            first, mask = struct.unpack_from(">HH", body, i)
            missing.add(first)
            missing.update((first + bit + 1) & 0xffff for bit in range(16) if mask & (1 << bit))
        cutoff = time.monotonic() - 1
        for sent, seq, stamp, payload, marker in reversed(self.recent):
            if not missing or sent < cutoff:
                break
            if seq in missing:
                self.packet(VP8 + 1, stamp, struct.pack(">H", seq) + payload, marker)
                missing.remove(seq)
        return bool(missing)

    def unpack_audio(self, packet):
        if len(packet) < 2 or packet[1] & 127 != OPUS:
            return None
        return self.unpack(packet)

    def unpack(self, packet):
        if len(packet) < 33 or packet[0] >> 6 != 2:
            return None
        end = 12 + 4 * (packet[0] & 15)
        if packet[0] & 16:
            end += 4
        if end + 20 >= len(packet):
            return None
        try:
            frame = bindings.crypto_aead_xchacha20poly1305_ietf_decrypt(
                packet[end:-4], packet[:end], packet[-4:] + bytes(20), self.key)
        except exceptions.CryptoError:
            return None
        if packet[0] & 16:
            frame = frame[4 * int.from_bytes(packet[end-2:end], "big"):]
        if packet[0] & 32 and frame and frame[-1]:
            frame = frame[:-frame[-1]]
        return frame


def start(description, device=None):
    pipe = Gst.parse_launch(description)
    if device:
        # Device IDs are opaque OS strings. Never interpolate them into pipeline syntax.
        pipe.get_by_name("input").set_property("device", device)
    if pipe.set_state(Gst.State.PLAYING) == Gst.StateChangeReturn.FAILURE:
        pipe.set_state(Gst.State.NULL)
        raise RuntimeError("Could not start media device")
    return pipe


def mic_factory():
    return "wasapi2src" if sys.platform == "win32" else "pulsesrc"


def microphones():
    monitor = Gst.DeviceMonitor.new()
    # PipeWire's provider can hide the Pulse devices that pulsesrc actually accepts.
    monitor.set_show_all_devices(True)
    monitor.add_filter("Audio/Source", None)
    if not monitor.start():
        return []
    try:
        devices = {}
        for dev in monitor.get_devices():
            src = dev.create_element(None)
            if not src or src.get_factory().get_name() != mic_factory():
                continue
            key = src.get_property("device")
            if key and not key.endswith(".monitor"):
                devices[key] = dev.get_display_name()
        return [dict(id=k, name=v) for k, v in devices.items()]
    finally:
        monitor.stop()


def microphone(source=None, *, device=None, gain=100):
    source = source or mic_factory()
    gain = max(1, min(400, int(gain)))
    # Measure exactly the mono signal fed to the speech encoder, after software gain.
    description = (source + " name=input ! audioconvert ! audioresample "
                   "! audio/x-raw,format=S16LE,rate=48000,channels=1 "
                   f"! volume name=gain volume={gain / 100} "
                   "! level interval=100000000 post-messages=true "
                   "! opusenc audio-type=voice bitrate=64000 frame-size=20 "
                   "! appsink name=frames sync=false max-buffers=8 drop=true")
    return start(description, device) if device else start(description)


class MicMeter:
    """Poll on the media worker. Pass only scalar measurements to GTK."""
    def __init__(self, pipe, sent=0):
        self.bus = pipe.get_bus()
        self.src = pipe.get_by_name("input")
        self.started = self.last_level = time.monotonic()
        self.last_sent = sent
        self.rate = 0
        self.name = None

    def poll(self, sent=0):
        now = time.monotonic()
        level = None
        flags = Gst.MessageType.ELEMENT | Gst.MessageType.ERROR | Gst.MessageType.EOS
        while msg := self.bus.pop_filtered(flags):
            if msg.type != Gst.MessageType.ELEMENT:
                raise RuntimeError("Microphone stopped")
            data = msg.get_structure()
            if data and data.get_name() == "level":
                level = data
        if level is None:
            if now - self.last_level > 3:
                raise RuntimeError("No microphone samples")
            return None
        self.last_level = now
        if now - self.started >= 0.5:
            self.rate = round((sent - self.last_sent) / (now - self.started))
            self.started, self.last_sent = now, sent
        if self.name is None or self.started == now:
            self.name = self.src.get_property("device-name") if self.src.find_property("device-name") else None
        def db(key):
            return round(max(-100, min(0, max(level.get_value(key)))))
        return dict(peak=db("peak"), rms=db("rms"), source=self.name or "", sent=sent, rate=self.rate)


def camera_source(device):
    if sys.platform == "win32":
        return "mfvideosrc ! video/x-raw;image/jpeg ! decodebin"
    if not re.fullmatch(r"/dev/video[0-9]+", device):
        raise ValueError("Invalid capture device")
    return (f"v4l2src device={device} do-timestamp=true ! "
            "video/x-raw;image/jpeg ! decodebin")


def video(source, width=640, height=480):
    # Drop stale raw frames before encoding. Dropping encoded delta frames
    # breaks the reference chain until the next keyframe.
    return start(source + " ! videoconvert ! videoscale ! videorate ! "
                 f"video/x-raw,format=I420,width={width},height={height},framerate=30/1 ! tee name=t "
                 "t. ! queue leaky=downstream max-size-buffers=2 ! vp8enc name=encoder deadline=1 cpu-used=8 "
                 "threads=2 target-bitrate=1200000 end-usage=cbr error-resilient=default keyframe-max-dist=24 ! "
                 "appsink name=frames sync=false max-buffers=2 drop=false "
                 "t. ! queue leaky=downstream max-size-buffers=1 ! videorate drop-only=true ! "
                 "videoscale ! video/x-raw,width=240,height=135,framerate=8/1 ! "
                 "jpegenc quality=75 ! appsink name=preview sync=false max-buffers=1 drop=true")


def force_keyframe(pipe):
    event = GstVideo.video_event_new_upstream_force_key_unit(Gst.CLOCK_TIME_NONE, True, 0)
    return pipe.get_by_name("encoder").get_static_pad("src").send_event(event)


def pull(sink):
    sample = sink.try_pull_sample(0)
    if sample:
        buf = sample.get_buffer()
        return buf.extract_dup(0, buf.get_size())


def h264_decoder():
    for plugin in ("avdec_h264", "openh264dec"):
        if Gst.ElementFactory.find(plugin) and Gst.ElementFactory.find("h264parse"):
            return plugin


class VideoReceiver:
    """Reassemble RTP before DAVE. Only authenticated frames reach the decoder."""

    def __init__(self, ssrc, pt):
        self.ssrc, self.pt = ssrc, pt
        if pt == VP8:
            encoding, depay = "VP8", "rtpvp8depay wait-for-keyframe=true"
            decoder = "video/x-vp8,framerate=30/1 ! vp8dec threads=2"
        elif pt == H264 and (codec := h264_decoder()):
            encoding = "H264"
            caps = "video/x-h264,stream-format=byte-stream,alignment=au"
            depay = "rtph264depay wait-for-keyframe=true ! " + caps
            if codec == "avdec_h264":
                codec += " max-threads=2"
            decoder = caps + ",framerate=30/1 ! h264parse ! " + codec
        else:
            raise ValueError("Unsupported video codec")
        self.assemble = start(
            "appsrc name=packets is-live=true do-timestamp=true format=time "
            "max-buffers=512 leaky-type=downstream "
            f"caps=application/x-rtp,media=video,clock-rate=90000,encoding-name={encoding},payload={pt} "
            "! rtpjitterbuffer latency=90 do-lost=true "
            f"! {depay} ! appsink name=encoded sync=false max-buffers=24 drop=true")
        try:
            self.decode = start(
                "appsrc name=frames is-live=true do-timestamp=true format=time "
                f"max-buffers=24 leaky-type=downstream caps={decoder} "
                "! videorate drop-only=true max-rate=15 ! videoscale ! videoconvert "
                "! video/x-raw,format=I420,width=960,height=540,pixel-aspect-ratio=1/1 "
                "! jpegenc quality=82 ! appsink name=images sync=false max-buffers=1 drop=true")
        except Exception:
            self.assemble.set_state(Gst.State.NULL)
            raise
        self.packets = self.assemble.get_by_name("packets")
        self.encoded = self.assemble.get_by_name("encoded")
        self.frames = self.decode.get_by_name("frames")
        self.images = self.decode.get_by_name("images")

    def push(self, packet, payload, rtx):
        # Remove RTP extensions and restore the original sequence for RTX.
        seq = payload[:2] if rtx else packet[2:4]
        header = bytes((0x80, self.pt | (packet[1] & 128))) + seq + packet[4:8] + self.ssrc.to_bytes(4, "big")
        self.packets.push_buffer(Gst.Buffer.new_wrapped(header + (payload[2:] if rtx else payload)))

    def poll(self, session, uid):
        for pipe in (self.assemble, self.decode):
            if pipe.get_bus().pop_filtered(Gst.MessageType.ERROR | Gst.MessageType.EOS):
                raise RuntimeError("Video decoder stopped")
        while frame := pull(self.encoded):
            try:
                clear = session.decrypt(uid, davey.MediaType.video, frame)
            except (ValueError, RuntimeError):
                continue  # Incomplete frame or group transition.
            buf = Gst.Buffer.new_wrapped(clear)
            buf.duration = Gst.SECOND // 30
            self.frames.push_buffer(buf)
        return pull(self.images)

    def stop(self):
        self.assemble.set_state(Gst.State.NULL)
        self.decode.set_state(Gst.State.NULL)


class Playback:
    def __init__(self, sink=None):
        self.sink = sink or ("wasapi2sink" if sys.platform == "win32" else "pulsesink")
        self.pipes = {}

    def push(self, ssrc, header, frame):
        if ssrc not in self.pipes:
            self.pipes[ssrc] = start(
                "appsrc name=source is-live=true do-timestamp=true format=time "
                "caps=application/x-rtp,media=audio,clock-rate=48000,encoding-name=OPUS,payload=120 "
                "! rtpjitterbuffer latency=80 drop-on-latency=true ! rtpopusdepay ! opusdec plc=true "
                "! audioconvert ! audioresample ! " + self.sink)
        pipe = self.pipes[ssrc]
        if pipe.get_bus().pop_filtered(Gst.MessageType.ERROR):
            self.stop(ssrc)
            raise RuntimeError("Audio output failed")
        # Strip the transport extensions, preserving RTP sequence and time for jitter correction.
        buf = Gst.Buffer.new_wrapped(b"\x80" + header[1:12] + frame)
        pipe.get_by_name("source").push_buffer(buf)

    def stop(self, ssrc=None):
        for key in list(self.pipes):
            if ssrc is None or key == ssrc:
                self.pipes.pop(key).set_state(Gst.State.NULL)
