// Keep media off the GTK thread. Each connection has a private pair of pipes.
// The first line carries the transient voice handshake. Later lines are controls.
local GLib = import("GLib")
local Gio = import("Gio")
local Gdk = import("Gdk", "4.0")
local source = GLib.path_get_dirname(GLib.path_get_dirname(__FILE__))

class VoiceConnection {
    child = null
    notify = null
    ready = false

    constructor(callback) { notify = callback }

    function connect(options) {
        local root = import("system").paths.app_share
        if (root == null || root == "") root = source
        local windows = import("system").os.name == "windows"
        local script = GLib.build_filenamev([root, "native", windows ? "voice.py" : "voice.sh"])
        if (!GLib.file_test(script, GLib.FileTest.is_regular)) {
            notify({error="Missing VDC voice worker"})
            return
        }
        local self = this
        try {
            local launcher = Gio.SubprocessLauncher.new(Gio.SubprocessFlags.stdin_pipe | Gio.SubprocessFlags.stdout_pipe)
            local argv = ["/bin/bash", script]
            if (windows) {
                // The Python bundle supplies its own GStreamer plugins and typelibs.
                foreach (name in ["GST_PLUGIN_PATH", "GST_PLUGIN_SYSTEM_PATH", "GST_PLUGIN_PATH_1_0",
                                  "GST_PLUGIN_SYSTEM_PATH_1_0", "GST_PLUGIN_SCANNER", "GST_REGISTRY",
                                  "GI_TYPELIB_PATH", "GIO_MODULE_DIR", "GIO_EXTRA_MODULES"])
                    launcher.unsetenv(name)
                local python = GLib.getenv("VDC_PYTHON")
                if (python == null) python = GLib.getenv("PISSCHORD_PYTHON")
                argv = python != null ? [python, "-B", script] : ["python.exe", "-B", script]
            }
            child = launcher.spawnv(argv)
            local input = Gio.DataInputStream.new(child.get_stdout_pipe())
            local read = async function() {
                while (self.child != null) {
                    local line = await input.read_line_async(0)
                    if (self.child == null) return
                    if (line == null) break
                    local msg = sqgi.json.parse(line)
                    if ("ready" in msg && !("share" in msg) && !("view" in msg)) self.ready = true
                    self.notify(msg)
                }
                if (self.child != null) self.notify({error="Voice worker stopped"})
            }
            read().catch(function(e) {
                if (self.child != null) self.notify({error="Voice worker stopped unexpectedly"})
            })
            send(options)
        } catch (e) {
            notify({error="Could not launch voice worker"})
        }
    }

    function send(options) {
        if (child == null) return
        try {
            local data = sqgi.json.stringify(options) + "\n"
            local n = child.get_stdin_pipe().write_bytes(GLib.Bytes.new(data), null)
            if (n != data.len()) throw "Incomplete voice command"
        } catch (e) { notify({error="Voice worker unavailable"}) }
    }

    function close() {
        local p = child
        child = null
        ready = false
        notify = null
        if (p != null) {
            try { p.force_exit() } catch (e) {}
        }
    }
}

class VoiceManager {
    state = null
    gateway = null
    make_connection = null
    guild_id = null
    channel_id = null
    channel_name = ""
    voice_session_id = null
    pending_server = null
    ring_on_ready = null
    voice_conn = null
    join_timer = 0
    failed = false
    muted = false
    deafened = false
    muted_before_deafen = false
    mic = null
    ptt_held = 0
    server_muted = false
    suppressed = false
    camera_on = false
    camera_device = null
    screen_on = false
    screen_ready = false
    stream_key = null
    _stream_id = null
    pending_stream = null
    share_id = 0
    stream_started = false
    stream_status = ""
    status_text = "Disconnected"
    on_preview_frame = null
    encrypted = false
    viewing = null
    view_id = 0
    view_timer = 0

    constructor(app_state, gw, factory = null) {
        state = app_state
        gateway = gw
        make_connection = factory != null ? factory : @(cb) VoiceConnection(cb)
        local self = this
        state.bus.on("call_deleted", function(d) {
            if (self.guild_id == null && self.channel_id != null && d.get("channel_id", null) == self.channel_id)
                self._reset()
        })
        state.bus.on("voice_state_update", function(d) {
            if (!self._same_guild(d) || self.state.me == null) return
            if (self.viewing != null && d.user_id.tostring() == self.viewing.uid) {
                local flag = self.viewing.screen ? "self_stream" : "self_video"
                if (d.get("channel_id", null) != self.channel_id || !d.get(flag, false))
                    self.stop_viewing()
            }
            if (d.user_id.tostring() != self.state.me.id.tostring()) return
            if (!("channel_id" in d) || d.channel_id == null) {
                // A previous leave can be delivered after a new join request.
                if (self.voice_session_id != null) self._reset()
                return
            }
            if (d.channel_id.tostring() != self.channel_id || !("session_id" in d) || d.session_id == null) return
            self.server_muted = d.get("mute", false)
            self.suppressed = d.get("suppress", false)
            if (self.server_muted || self.suppressed) self.release_ptt()
            self.state.bus.emit("voice_ui_changed", null)
            self.voice_session_id = d.session_id.tostring()
            self._try_connect()
        })
        state.bus.on("voice_server_update", function(d) {
            if (!self._same_guild(d)) return
            self.stop_viewing()
            if (self.screen_on) self.stop_screen_share()
            if (self.voice_conn != null) self.voice_conn.close()
            self.voice_conn = null
            self.ptt_held = 0
            self.mic = null
            self.encrypted = false
            self.pending_server = ("endpoint" in d && d.endpoint != null) ? d : null
            self._watch_join()
            if (self.pending_server == null) self.set_status("Waiting for voice server…")
            self._try_connect()
        })
        state.bus.on("stream_create", function(d) {
            if (self._watched_stream(d)) {
                self.viewing.server_id = d.get("rtc_server_id", null)
                self._try_watch()
                return
            }
            if (!self._own_stream(d) || !("rtc_server_id" in d) || d.rtc_server_id == null) return
            self._stream_id = d.rtc_server_id.tostring()
            if ("paused" in d && d.paused) self.gateway.send_stream_set_paused(self.stream_key, false)
            self._try_stream()
        })
        state.bus.on("stream_server_update", function(d) {
            if (self._watched_stream(d)) {
                if (d.get("endpoint", null) == null) {
                    self.stop_viewing(false, "Screen share unavailable")
                    return
                }
                self.viewing.server = d
                self._try_watch()
                return
            }
            if (!self._own_stream(d) || self.stream_started) return
            self.pending_stream = d.endpoint != null ? d : null
            self._try_stream()
        })
        state.bus.on("stream_delete", function(d) {
            if (self._watched_stream(d)) {
                self.stop_viewing(false, "Screen share ended or unavailable")
                return
            }
            if (!self._own_stream(d)) return
            local starting = !self.screen_ready
            self.stop_screen_share(false)
            if (starting) self.set_status("Discord declined the stream. Check Video permission.")
        })
    }

    function _watched_stream(d) {
        return viewing != null && viewing.screen && d != null && d.get("stream_key", null) == viewing.key
    }

    function watch(uid, screen) {
        if (!is_connected() || uid == state.me.id.tostring()) return
        if (viewing != null && viewing.uid == uid && viewing.screen == screen) {
            state.bus.emit("view_open", viewing)
            return
        }
        stop_viewing()
        view_id++
        viewing = {uid=uid, screen=screen, server_id=null, server=null, started=false,
                   key=screen ? "guild:" + guild_id + ":" + channel_id + ":" + uid : null}
        state.bus.emit("view_open", viewing)
        local self = this
        view_timer = sqgi.timeout_add(25000, function() {
            self.view_timer = 0
            self.stop_viewing(true, "No video received. Try reopening the feed.")
            return false
        })
        if (screen) {
            if (gateway.send_stream_watch(viewing.key) == false)
                stop_viewing(false, "Cannot watch while Discord is offline")
        } else {
            viewing.started = true
            voice_conn.send({watch="camera", target=uid, view=view_id})
        }
    }

    function _try_watch() {
        local v = viewing
        if (v.started || v.server == null || v.server_id == null) return
        v.started = true
        local server = v.server
        v.server = null
        voice_conn.send({watch="screen", stream=true, target=v.uid, view=view_id,
            server_id=v.server_id.tostring(), user_id=state.me.id.tostring(),
            session_id=voice_session_id, endpoint=server.endpoint, token=server.token})
    }

    function stop_viewing(notify_gateway = true, reason = null) {
        if (viewing == null) return
        local v = viewing
        viewing = null
        if (view_timer != 0) sqgi.source_remove(view_timer)
        view_timer = 0
        if (notify_gateway && v.screen) gateway.send_stream_delete(v.key)
        if (v.started && is_connected()) voice_conn.send({watch="stop"})
        state.bus.emit("view_closed", null)
        if (reason != null) set_status(reason)
    }

    function _view_event(msg) {
        if (viewing == null || msg.view != view_id) return
        if ("error" in msg) { stop_viewing(true, msg.error); return }
        if (!("frame" in msg)) return
        local tex = null
        try {
            tex = Gdk.Texture.new_from_bytes(GLib.Bytes.new(GLib.base64_decode(msg.frame)))
        } catch (e) { return }
        if (view_timer != 0) sqgi.source_remove(view_timer)
        view_timer = 0
        state.bus.emit("view_frame", tex)
    }

    function _own_stream(d) {
        return screen_on && stream_key != null && d != null && "stream_key" in d && d.stream_key == stream_key
    }

    function _same_guild(d) {
        if (channel_id == null || d == null) return false
        if (guild_id != null) return d.get("guild_id", null) != null && d.guild_id.tostring() == guild_id
        if (d.get("guild_id", null) != null) return false
        return d.get("channel_id", null) == channel_id ||
            ("user_id" in d && d.get("channel_id", null) == null && d.get("session_id", null) == voice_session_id)
    }

    function is_connected() { return voice_conn != null && voice_conn.ready }

    function set_status(text) {
        status_text = text
        state.bus.emit("voice_ui_changed", null)
    }

    function _cancel_timer() {
        if (join_timer != 0) sqgi.source_remove(join_timer)
        join_timer = 0
    }

    function _watch_join() {
        _cancel_timer()
        local self = this
        join_timer = sqgi.timeout_add(35000, function() {
            self.join_timer = 0
            self._fail("Voice join timed out. Check Connect permission and network.")
            return false
        })
    }

    function join_channel(gid, cid, cname, on_ready = null) {
        if (channel_id != null) leave_channel()
        failed = false
        guild_id = gid == null ? null : gid.tostring()
        ring_on_ready = on_ready
        channel_id = cid.tostring()
        channel_name = cname != null ? cname : "Voice"
        _watch_join()
        set_status("Joining voice…")
        if (gateway.send_voice_state(guild_id, channel_id, muted, deafened, false) == false) {
            _fail("Discord gateway offline. Reconnect and retry.")
        }
    }

    function _fail(reason) {
        leave_channel()
        failed = true
        set_status(reason)
    }

    function leave_channel() {
        stop_viewing()
        if (stream_key != null) gateway.send_stream_delete(stream_key)
        if (channel_id != null) gateway.send_voice_state(guild_id, null, false, false, false)
        _reset()
    }

    function _reset() {
        stop_viewing(false)
        _cancel_timer()
        if (voice_conn != null) voice_conn.close()
        voice_conn = pending_stream = null
        stream_status = ""
        stream_started = false
        voice_session_id = pending_server = null
        ring_on_ready = null
        guild_id = channel_id = stream_key = _stream_id = null
        channel_name = ""
        failed = encrypted = screen_on = screen_ready = camera_on = false
        mic = null
        ptt_held = 0
        server_muted = suppressed = false
        camera_device = null
        set_status("Disconnected")
    }

    function _try_connect() {
        if (pending_server == null || voice_session_id == null || voice_conn != null) return
        local server = pending_server
        pending_server = null
        set_status("Connecting voice gateway…")
        local self = this
        voice_conn = make_connection(function(event) {
            if ("view" in event) self._view_event(event)
            else if ("share" in event) {
                if (self.screen_on && self.share_id == event.share) self._stream_event(event)
            } else self._event(event)
        })
        voice_conn.connect({
            server_id = guild_id != null ? guild_id : channel_id, channel_id = channel_id, user_id = state.me.id.tostring(),
            session_id = voice_session_id, endpoint = server.endpoint, token = server.token, stream = false
        })
    }

    function _voice_status() {
        if (screen_on) return stream_status
        if (!is_connected()) return "Joining voice…"
        return encrypted ? "Voice connected" : "Connected · Waiting for peers"
    }

    function _preview(msg, kind) {
        if (on_preview_frame == null) return
        local bytes = GLib.Bytes.new(GLib.base64_decode(msg.preview))
        on_preview_frame(kind, Gdk.Texture.new_from_bytes(bytes))
    }

    function _event(msg) {
        if ("mic" in msg) {
            if (!input_closed() && encrypted) {
                mic = msg.mic
                state.bus.emit("mic_level", mic)
            }
            return
        }
        if ("camera_user" in msg) {
            if (guild_id == null) return
            local uid = msg.camera_user
            if (msg.available && (!(guild_id in state.voice_media) || !(uid in state.voice_media[guild_id])))
                state.update_voice_member(guild_id, {channel_id=channel_id, user_id=uid, self_video=true})
            if (guild_id in state.voice_media && uid in state.voice_media[guild_id]) {
                state.voice_media[guild_id][uid].camera = msg.available
                state.bus.emit("channels_updated", {guild_id=guild_id})
            }
            if (!msg.available && viewing != null && !viewing.screen && viewing.uid == uid) stop_viewing()
        }
        else if ("error" in msg) _fail(msg.error)
        else if ("status" in msg) set_status(msg.status)
        else if ("warning" in msg) set_status(msg.warning)
        else if ("ready" in msg) {
            _cancel_timer()
            _controls()
            if (ring_on_ready != null) {
                local ring = ring_on_ready
                ring_on_ready = null
                ring(channel_id)
            }
        } else if ("encrypted" in msg) {
            encrypted = msg.encrypted
            if (!encrypted) {
                mic = null
                release_ptt()
            }
            set_status(_voice_status())
        } else if ("failed" in msg) {
            if (msg.failed == "mic") muted = true
            else camera_on = false
            _update()
            set_status(msg.failed == "mic" ? "Microphone unavailable" : "Camera unavailable or busy")
        } else if ("preview" in msg && camera_on && !screen_ready) _preview(msg, "webcam")
    }

    function ptt_enabled() { return state.config.get("push_to_talk", false) }
    function ptt_key() { return state.config.get("ptt_key", "F8") }
    function input_closed() { return muted || deafened || (ptt_enabled() && !ptt_held) }

    function set_ptt(enabled, key) {
        state.config.push_to_talk <- enabled
        state.config.ptt_key <- key
        ptt_held = 0
        _controls()
        state.bus.emit("audio_settings_changed", null)
        state.bus.emit("voice_ui_changed", null)
    }

    // Gate only the microphone worker. Explicit mute and deafen stay separate
    // so holding a key cannot undo them or flood the Discord state gateway.
    function release_ptt() { hold_ptt(ptt_held, false) }

    function hold_ptt(source, down) {
        if (down && (!ptt_enabled() || !is_connected() || !encrypted ||
                     muted || deafened || server_muted || suppressed)) return
        local previous = ptt_held
        ptt_held = down ? (previous | source) : (previous & ~source)
        if ((previous == 0) == (ptt_held == 0)) return
        _controls()
        state.bus.emit("voice_ui_changed", null)
    }

    function input_status() {
        if (channel_id == null) return "No active call"
        if (server_muted) return "Server muted"
        if (suppressed) return "Listening only"
        if (guild_id != null && channel_id in state.channels && state.my_role_ids(guild_id) != null &&
            !state.missing_roles(guild_id) && !(state._channel_permissions(guild_id, state.channels[channel_id]) & 2097152))
            return "No Speak permission"
        if (deafened) return "Deafened"
        if (muted) return "Microphone muted"
        if (!encrypted) return "Waiting for voice"
        if (ptt_enabled() && !ptt_held) return "Hold " + ptt_key() + " to talk"
        if (mic == null) return "Opening microphone…"
        if (mic.peak < -65) return "Very low input"
        return mic.rate + " packets/s sent"
    }

    function set_input(device, gain) {
        if (device != state.config.get("input_device", "")) mic = null
        state.config.input_device <- device
        state.config.input_gain <- gain
        _controls()
        state.bus.emit("audio_settings_changed", null)
    }

    function _controls() {
        if (muted || deafened) ptt_held = 0
        if (input_closed()) mic = null
        if (is_connected()) voice_conn.send({
            muted = input_closed(), deaf = deafened, camera = camera_on ? camera_device : null,
            input_device = state.config.get("input_device", ""), input_gain = state.config.get("input_gain", 100)
        })
    }

    function _update() {
        _controls()
        if (channel_id != null) gateway.send_voice_state(guild_id, channel_id, muted, deafened, camera_on)
        state.bus.emit("voice_ui_changed", null)
    }

    function toggle_mute() {
        muted = !muted
        if (!muted) deafened = false
        _update()
    }

    function toggle_deafen() {
        if (!deafened) muted_before_deafen = muted
        deafened = !deafened
        muted = deafened || muted_before_deafen
        _update()
    }

    function toggle_webcam(device = null) {
        if (!is_connected()) return
        camera_on = !camera_on
        camera_device = device
        _update()
        if (is_connected()) set_status(_voice_status())
    }

    function _share_status(text) {
        stream_status = text
        set_status(text)
    }

    function toggle_screen_share() {
        if (!is_connected()) return
        if (screen_on) { stop_screen_share(); return }
        screen_on = true
        share_id++
        _share_status("Choose a screen or window…")
        voice_conn.send({desktop="select", share=share_id})
    }

    function _stream_event(msg) {
        if ("error" in msg) {
            stop_screen_share()
            set_status(msg.error)
        } else if ("selected" in msg) {
            stream_key = (guild_id == null ? "call:" : "guild:" + guild_id + ":") + channel_id + ":" + state.me.id
            _share_status("Starting Go Live…")
            if (gateway.send_stream_create(guild_id, channel_id) == false) {
                stop_screen_share(false)
                set_status("Cannot share while Discord is offline")
            }
        } else if ("preview" in msg) {
            if (!screen_ready) {
                screen_ready = true
                state.bus.emit("voice_ui_changed", null)
            }
            _preview(msg, "desktop")
        } else if ("status" in msg) _share_status(msg.status)
        else if ("ready" in msg) _share_status("Starting desktop capture…")
        else if ("live" in msg) {
            if (msg.live) screen_ready = true
            _share_status(msg.live ? "Live · Desktop" : "Sharing · Waiting for viewers")
        }
    }

    function _try_stream() {
        if (!screen_on || stream_started || _stream_id == null || pending_stream == null) return
        stream_started = true
        local server = pending_stream
        pending_stream = null
        voice_conn.send({
            desktop="start", share=share_id, stream=true,
            server_id=_stream_id, user_id=state.me.id.tostring(), session_id=voice_session_id,
            token=server.token, endpoint=server.endpoint
        })
    }

    function stop_screen_share(notify_gateway = true) {
        screen_on = screen_ready = stream_started = false
        stream_status = ""
        if (notify_gateway && stream_key != null) gateway.send_stream_delete(stream_key)
        stream_key = _stream_id = pending_stream = null
        if (is_connected()) {
            set_status(_voice_status())
            voice_conn.send({desktop="stop"})
        }
    }
}

return {VoiceManager = VoiceManager, VoiceConnection = VoiceConnection}
