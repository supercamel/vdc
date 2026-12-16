// src/gateway.nut — Live Discord Gateway v10 WebSocket Client (libsoup 3.0)

local Roster = import("roster.nut")
local Settings = import("server_settings.nut")
local GLib = import("GLib")
local Gio  = import("Gio")
local Soup = import("Soup", "3.0")

local GATEWAY_URL = "wss://gateway.discord.gg/?v=10&encoding=json"

// Minimal protobuf reader for Discord PreloadedUserSettings.guild_folders (field 14)
function _pb_read_varint(buf, pos, end) {
    local val = 0
    local shift = 0
    while (pos < end) {
        local b = buf[pos++] & 0xFF
        val = val | ((b & 0x7F) << shift)
        if ((b & 0x80) == 0) return [val, pos]
        shift += 7
        if (shift >= 64) break
    }
    return [val, pos]
}

function _pb_read_fixed64(buf, pos) {
    local v = 0
    for (local k = 7; k >= 0; k--) {
        v = (v << 8) | (buf[pos + k] & 0xFF)
    }
    return v
}

function _pb_skip_field(buf, pos, end, wire_type) {
    if (wire_type == 0) {
        return _pb_read_varint(buf, pos, end)[1]
    } else if (wire_type == 1) {
        return pos + 8
    } else if (wire_type == 2) {
        local r = _pb_read_varint(buf, pos, end)
        return r[1] + r[0]
    } else if (wire_type == 5) {
        return pos + 4
    }
    return end
}

function _pb_parse_guild_folder(buf, pos, end, out) {
    while (pos < end) {
        local tag_r = _pb_read_varint(buf, pos, end)
        local tag = tag_r[0]
        pos = tag_r[1]
        local field_num = tag >> 3
        local wire_type = tag & 7
        if (field_num == 1 && wire_type == 2) {
            // Packed repeated fixed64 guild_ids
            local len_r = _pb_read_varint(buf, pos, end)
            local p = len_r[1]
            local sub_end = p + len_r[0]
            if (sub_end > end) sub_end = end
            while (p + 8 <= sub_end) {
                out.append(_pb_read_fixed64(buf, p).tostring())
                p += 8
            }
            pos = sub_end
        } else if (field_num == 1 && wire_type == 1) {
            if (pos + 8 <= end) out.append(_pb_read_fixed64(buf, pos).tostring())
            pos += 8
        } else {
            pos = _pb_skip_field(buf, pos, end, wire_type)
        }
    }
}

function _pb_parse_guild_folders_msg(buf, pos, end) {
    local from_folders = []
    local from_positions = []
    while (pos < end) {
        local tag_r = _pb_read_varint(buf, pos, end)
        local tag = tag_r[0]
        pos = tag_r[1]
        local field_num = tag >> 3
        local wire_type = tag & 7
        if (field_num == 1 && wire_type == 2) {
            // repeated GuildFolder folders = 1
            local len_r = _pb_read_varint(buf, pos, end)
            local sub_end = len_r[1] + len_r[0]
            if (sub_end > end) sub_end = end
            _pb_parse_guild_folder(buf, len_r[1], sub_end, from_folders)
            pos = sub_end
        } else if (field_num == 2 && wire_type == 2) {
            // repeated fixed64 guild_positions = 2
            local len_r = _pb_read_varint(buf, pos, end)
            local p = len_r[1]
            local sub_end = p + len_r[0]
            if (sub_end > end) sub_end = end
            while (p + 8 <= sub_end) {
                from_positions.append(_pb_read_fixed64(buf, p).tostring())
                p += 8
            }
            pos = sub_end
        } else {
            pos = _pb_skip_field(buf, pos, end, wire_type)
        }
    }
    return (from_folders.len() > 0) ? from_folders : from_positions
}

function parse_guild_order_from_proto(b64) {
    if (b64 == null || typeof(b64) != "string" || b64.len() == 0) return []
    try {
        local raw = GLib.base64_decode(b64)
        local buf = sqgi.bytes_to_array(raw)
        local pos = 0
        local end = buf.len()
        while (pos < end) {
            local tag_r = _pb_read_varint(buf, pos, end)
            local tag = tag_r[0]
            pos = tag_r[1]
            local field_num = tag >> 3
            local wire_type = tag & 7
            if (field_num == 14 && wire_type == 2) {
                // PreloadedUserSettings.guild_folders = 14
                local len_r = _pb_read_varint(buf, pos, end)
                local sub_end = len_r[1] + len_r[0]
                if (sub_end > end) sub_end = end
                return _pb_parse_guild_folders_msg(buf, len_r[1], sub_end)
            } else {
                pos = _pb_skip_field(buf, pos, end, wire_type)
            }
        }
    } catch (e) {
        print("[gateway] user_settings_proto parse error: " + e + "\n")
    }
    return []
}

// Decode a GBytes* (userdata/userpointer from Soup.WebsocketConnection 'message' signal) into a Squirrel string
function decode_gbytes(bytes) {
    if (bytes == null) return ""
    local mis = Gio.MemoryInputStream.new_from_bytes(bytes)
    local out = ""
    while (true) {
        local chunk = mis.read_bytes(65536, null)
        if (chunk == null || chunk.get_size() == 0) break
        out += chunk.get_data()
    }
    return out
}

class DiscordGateway {
    state = null
    session = null
    ws = null

    token = ""
    auth_type = "user"
    bot_privileged_intents = true
    running = false
    reconnecting = false
    reconnect_attempts = 0

    heartbeat_source_id = 0
    heartbeat_interval_ms = 41250
    last_heartbeat_sent_us = 0
    waiting_for_ack = false

    constructor(app_state) {
        state = app_state
        session = Soup.Session.new()
    }

    function connect(tok, mode = "user") {
        disconnect()
        token = tok
        auth_type = mode
        bot_privileged_intents = true
        running = true
        reconnect_attempts = 0
        state.mode = "connecting"
        state.bus.emit("connection_changed", state.mode)
        _open_socket(GATEWAY_URL, false)
    }

    function disconnect() {
        running = false
        reconnecting = false
        _stop_heartbeat()
        if (ws != null) {
            try {
                ws.close(Soup.WebsocketCloseCode.normal, "Client disconnecting")
            } catch (e) {}
            ws = null
        }
        state.mode = "disconnected"
        state.gateway_ping = -1
        state.bus.emit("connection_changed", state.mode)
    }

    function _stop_heartbeat() {
        if (heartbeat_source_id != 0) {
            try { sqgi.source_remove(heartbeat_source_id) } catch (e) {}
            heartbeat_source_id = 0
        }
        waiting_for_ack = false
    }

    function _send_json(payload) {
        if (ws == null) return false
        try {
            ws.send_text(sqgi.json.stringify(payload))
            return true
        } catch (e) {
            print("[gateway] send_text error: " + e + "\n")
            return false
        }
    }

    function send_presence(status, custom_text = "") {
        state.my_status = status
        state.my_custom_status = custom_text
        local activities = []
        if (custom_text != null && custom_text != "") {
            activities.append({
                name = "Custom Status",
                type = 4,
                state = custom_text,
            })
        }
        _send_json({
            op = 3,
            d = {
                since = null,
                activities = activities,
                status = status,
                afk = (status == "idle"),
            }
        })
    }

    function request_guild_members(guild_id, limit = 100) {
        if (ws == null || guild_id == null) return
        if (auth_type == "bot" && !bot_privileged_intents) return
        _send_json({
            op = 8,
            d = {
                guild_id = guild_id.tostring(),
                query = "",
                limit = limit,
                presences = true,
            }
        })
    }

    // --- Voice & Go Live (Screen Share) Gateway Signaling ---

    function send_voice_state(guild_id, channel_id, self_mute = false, self_deaf = false, self_video = false) {
        return _send_json({
            op = 4,
            d = {
                guild_id = guild_id != null ? guild_id.tostring() : null,
                channel_id = channel_id != null ? channel_id.tostring() : null,
                self_mute = self_mute,
                self_deaf = self_deaf,
                self_video = self_video,
            }
        })
    }

    function send_stream_create(guild_id, channel_id) {
        return _send_json({
            op = 18,
            d = {
                type = guild_id == null ? "call" : "guild",
                guild_id = guild_id == null ? null : guild_id.tostring(),
                channel_id = channel_id.tostring(),
                preferred_region = null,
            }
        })
    }

    function send_stream_watch(stream_key) {
        return _send_json({op=20, d={stream_key=stream_key}})
    }

    function send_stream_delete(stream_key) {
        if (stream_key == null) return
        _send_json({
            op = 19,
            d = { stream_key = stream_key }
        })
    }

    function send_stream_set_paused(stream_key, paused) {
        if (stream_key == null) return
        _send_json({
            op = 22,
            d = { stream_key = stream_key, paused = paused }
        })
    }

    // Use direct GIO callback (not await) so 'message' handler is attached synchronously before OP 10 HELLO arrives
    function _open_socket(url, try_resume) {
        local self = this
        local msg = Soup.Message.new("GET", url)
        session.websocket_connect_async(msg, null, null, GLib.PRIORITY_DEFAULT, null, function(sess, res) {
            local conn = null
            try {
                conn = sess.websocket_connect_finish(res)
            } catch (e) {
                print("[gateway] connect error: " + e + "\n")
                self.state.bus.emit("gateway_error", e.tostring())
                if (self.running) self._schedule_reconnect(false)
                return
            }

            if (!self.running) {
                try { conn.close(Soup.WebsocketCloseCode.normal, "Stopped") } catch (e) {}
                return
            }

            // Allow large READY payloads (up to 32 MB)
            try { conn.set_max_incoming_payload_size(32 * 1024 * 1024) } catch (e) {}

            self.ws = conn
            self.reconnect_attempts = 0
            self._wire_socket(conn, try_resume)
        })
    }

    function _wire_socket(conn, try_resume) {
        local self = this
        local resume_pending = try_resume

        // SQGI GObject signals do NOT pass the emitter as arg 0
        conn.connect("message", function(data_type, bytes) {
            if (data_type != Soup.WebsocketDataType.text || bytes == null) return
            try {
                local raw = decode_gbytes(bytes)
                if (raw.len() == 0) return
                local pkt = sqgi.json.parse(raw)
                self._handle_packet(pkt, resume_pending)
                if (typeof(pkt) == "table" && "op" in pkt && pkt.op == 10) {
                    resume_pending = false
                }
            } catch (e) {
                print("[gateway] packet parse/dispatch error: " + e + "\n")
            }
        })

        conn.connect("closed", function() {
            local code = 0
            try { code = conn.get_close_code() } catch (e) {}
            print("[gateway] websocket closed (code=" + code + ")\n")
            self._stop_heartbeat()
            if (self.ws == conn) self.ws = null

            // If bot token rejected for privileged intents (4014), retry automatically with base intents
            if (code == 4014 && self.auth_type == "bot" && self.bot_privileged_intents) {
                self.bot_privileged_intents = false
                self.state.bus.emit("gateway_error", "Bot lacks privileged intents (4014); reconnecting with base intents...")
                self._schedule_reconnect(false)
                return
            }

            // Fatal auth/protocol codes
            if (code == 4004 || code == 4010 || code == 4011 || code == 4012 || code == 4013 || code == 4014) {
                self.running = false
                self.state.mode = "disconnected"
                self.state.bus.emit("connection_changed", self.state.mode)
                local msg = (code == 4004)
                    ? "Authentication failed (4004): invalid or expired token."
                    : ("Gateway closed with code " + code)
                self.state.bus.emit("auth_failed", msg)
                return
            }

            if (self.running) {
                local can_resume = (self.state.session_id != null && self.state.last_seq != null)
                self._schedule_reconnect(can_resume)
            }
        })

        conn.connect("error", function(err) {
            print("[gateway] websocket error: " + err + "\n")
        })
    }

    function _schedule_reconnect(try_resume) {
        if (reconnecting || !running) return
        reconnecting = true
        reconnect_attempts++
        local delay_ms = 1500 * reconnect_attempts
        if (delay_ms > 15000) delay_ms = 15000

        state.mode = "connecting"
        state.bus.emit("connection_changed", state.mode)

        local self = this
        sqgi.timeout_add(delay_ms, function() {
            self.reconnecting = false
            if (!self.running) return false
            local url = (try_resume && self.state.resume_gateway_url != null)
                ? (self.state.resume_gateway_url + "/?v=10&encoding=json")
                : GATEWAY_URL
            self._open_socket(url, try_resume)
            return false
        })
    }

    function _start_heartbeat(interval_ms) {
        _stop_heartbeat()
        heartbeat_interval_ms = interval_ms
        waiting_for_ack = false
        local self = this
        heartbeat_source_id = sqgi.timeout_add(interval_ms, function() {
            if (!self.running || self.ws == null) {
                self.heartbeat_source_id = 0
                return false
            }
            if (self.waiting_for_ack) {
                self.heartbeat_source_id = 0
                print("[gateway] missed HEARTBEAT_ACK, reconnecting\n")
                try { self.ws.close(4000, "Heartbeat timeout") } catch (e) {}
                return false
            }
            self._send_heartbeat()
            return true
        })
    }

    function _send_heartbeat() {
        waiting_for_ack = true
        last_heartbeat_sent_us = GLib.get_monotonic_time()
        _send_json({ op = 1, d = state.last_seq })
    }

    function _send_identify() {
        local d = {
            token = token,
            properties = {
                os = "Linux",
                browser = "Chrome",
                device = "",
            },
            presence = {
                status = state.my_status,
                activities = [],
                since = null,
                afk = false,
            },
        }
        if (auth_type == "bot") {
            if (bot_privileged_intents) {
                // GUILDS | GUILD_MEMBERS | GUILD_VOICE_STATES | GUILD_PRESENCES | GUILD_MESSAGES | GUILD_MESSAGE_REACTIONS | GUILD_MESSAGE_TYPING | DIRECT_MESSAGES | MESSAGE_CONTENT
                d["intents"] <- (1 << 0) | (1 << 1) | (1 << 7) | (1 << 8) | (1 << 9) | (1 << 10) | (1 << 11) | (1 << 12) | (1 << 15)
            } else {
                // Non-privileged intents fallback
                d["intents"] <- (1 << 0) | (1 << 7) | (1 << 9) | (1 << 10) | (1 << 11) | (1 << 12)
            }
        } else {
            d["capabilities"] <- 16381
        }
        _send_json({ op = 2, d = d })
    }

    function _send_resume() {
        _send_json({
            op = 6,
            d = {
                token = token,
                session_id = state.session_id,
                seq = state.last_seq,
            }
        })
    }

    function _handle_packet(pkt, try_resume) {
        if (typeof(pkt) != "table" || !("op" in pkt)) return
        if ("s" in pkt && pkt.s != null) {
            state.last_seq = pkt.s
        }

        local op = pkt.op
        local d = ("d" in pkt) ? pkt.d : null

        if (op == 10) {
            local interval = (typeof(d) == "table" && "heartbeat_interval" in d) ? d.heartbeat_interval : 41250
            _start_heartbeat(interval)
            if (try_resume && state.session_id != null) {
                _send_resume()
            } else {
                _send_identify()
            }
        } else if (op == 1) {
            _send_heartbeat()
        } else if (op == 11) {
            waiting_for_ack = false
            local now_us = GLib.get_monotonic_time()
            state.gateway_ping = ((now_us - last_heartbeat_sent_us) / 1000).tointeger()
            state.bus.emit("ping_updated", state.gateway_ping)
        } else if (op == 7) {
            if (ws != null) {
                try { ws.close(4000, "Server requested reconnect") } catch (e) {}
            }
        } else if (op == 9) {
            local resumable = (d == true)
            if (!resumable) {
                state.session_id = null
                state.last_seq = null
            }
            local self = this
            sqgi.timeout_add(2000, function() {
                if (!self.running || self.ws == null) return false
                if (resumable && self.state.session_id != null) self._send_resume()
                else self._send_identify()
                return false
            })
        } else if (op == 0) {
            local t = ("t" in pkt) ? pkt.t : ""
            _handle_dispatch(t, d)
        }
    }

    function _handle_dispatch(event_type, d) {
        if (event_type == "READY") {
            state.roster = null
            state.mode = "connected"
            if ("session_id" in d) state.session_id = d.session_id
            if ("resume_gateway_url" in d) state.resume_gateway_url = d.resume_gateway_url
            if ("user" in d && d.user != null) {
                state.me = d.user
                state.upsert_user(d.user)
            }
            if ("users" in d && typeof(d.users) == "array") {
                foreach (u in d.users) state.upsert_user(u)
            }
            if ("private_channels" in d && typeof(d.private_channels) == "array") {
                foreach (ch in d.private_channels) state.upsert_channel(ch)
            }
            if ("guilds" in d && typeof(d.guilds) == "array") {
                foreach (idx, g in d.guilds) {
                    if (g != null && !("unavailable" in g && g.unavailable)) {
                        state.upsert_guild(g)
                    }
                }
            }
            local prefs = d.get("user_guild_settings", null)
            if (typeof(prefs) == "table") prefs = prefs.get("entries", null)
            if (typeof(prefs) == "array") {
                foreach (entry in prefs) Settings.merge(state, entry, false)
            }
            // Apply official Discord server ordering from user_settings_proto (or legacy user_settings)
            local ordered_guilds = []
            if ("user_settings_proto" in d && typeof(d.user_settings_proto) == "string") {
                ordered_guilds = parse_guild_order_from_proto(d.user_settings_proto)
            }
            if (ordered_guilds.len() == 0 && "user_settings" in d && typeof(d.user_settings) == "table") {
                if ("guild_folders" in d.user_settings && typeof(d.user_settings.guild_folders) == "array") {
                    foreach (fld in d.user_settings.guild_folders) {
                        if (fld != null && "guild_ids" in fld && typeof(fld.guild_ids) == "array") {
                            foreach (gid in fld.guild_ids) ordered_guilds.append(gid.tostring())
                        }
                    }
                } else if ("guild_positions" in d.user_settings && typeof(d.user_settings.guild_positions) == "array") {
                    foreach (gid in d.user_settings.guild_positions) ordered_guilds.append(gid.tostring())
                }
            }
            if (ordered_guilds.len() > 0) {
                state.apply_guild_order(ordered_guilds)
            }
            if ("merged_members" in d && typeof(d.merged_members) == "array" && "guilds" in d && typeof(d.guilds) == "array") {
                foreach (idx, mlist in d.merged_members) {
                    if (idx < d.guilds.len() && d.guilds[idx] != null && "id" in d.guilds[idx] && typeof(mlist) == "array") {
                        local gid = d.guilds[idx].id.tostring()
                        foreach (m in mlist) state.upsert_member(gid, m)
                    }
                }
            }
            if ("merged_presences" in d && typeof(d.merged_presences) == "table") {
                if ("friends" in d.merged_presences && typeof(d.merged_presences.friends) == "array") {
                    foreach (p in d.merged_presences.friends) {
                        if (p != null && "user_id" in p) {
                            state.presences[p.user_id.tostring()] <- {
                                status = ("status" in p && p.status != null) ? p.status : "offline",
                                activities = ("activities" in p && typeof(p.activities) == "array") ? p.activities : [],
                            }
                        }
                    }
                }
            }
            if ("relationships" in d && typeof(d.relationships) == "array") {
                state.relationships = {}
                foreach (rel in d.relationships) state.update_relationship(rel)
            }
            if ("read_state" in d && d.read_state != null) {
                local entries = null
                if (typeof(d.read_state) == "array") entries = d.read_state
                else if (typeof(d.read_state) == "table" && "entries" in d.read_state && typeof(d.read_state.entries) == "array") entries = d.read_state.entries
                if (entries != null) {
                    foreach (rs in entries) {
                        if (rs != null && "id" in rs) {
                            local cid = rs.id.tostring()
                            local last_read = ("last_message_id" in rs) ? rs.last_message_id : null
                            local ch_last = (cid in state.channels && "last_message_id" in state.channels[cid]) ? state.channels[cid].last_message_id : null
                            local is_unread = (ch_last != null && last_read != null && ch_last.tostring() != last_read.tostring())
                            state.read_states[cid] <- {
                                last_message_id = last_read,
                                mention_count = ("mention_count" in rs && rs.mention_count != null) ? rs.mention_count : 0,
                                unread = is_unread,
                            }
                        }
                    }
                }
            }
            state.bus.emit("connection_changed", state.mode)
            state.bus.emit("ready", d)
        } else if (event_type == "READY_SUPPLEMENTAL") {
            foreach (g in d.get("guilds", [])) {
                if (g == null || !("id" in g) || !("voice_states" in g)) continue
                local gid = g.id.tostring()
                state.set_voice_members(gid, g.voice_states)
                if (gid == state.selected_guild_id) state.bus.emit("channels_updated", {guild_id=gid})
            }
        } else if (event_type == "PASSIVE_UPDATE_V1" || event_type == "PASSIVE_UPDATE_V2") {
            local gid = d.guild_id.tostring()
            if (event_type == "PASSIVE_UPDATE_V1") {
                state.set_voice_members(gid, d.get("voice_states", []))
            } else {
                foreach (uid in d.get("removed_voice_states", [])) state.update_voice_member(gid, {user_id=uid})
                foreach (vs in d.get("updated_voice_states", [])) state.update_voice_member(gid, vs)
            }
            if (gid == state.selected_guild_id) state.bus.emit("channels_updated", {guild_id=gid})
        } else if (event_type == "RESUMED") {
            state.mode = "connected"
            Roster.subscribe(this, false, true)
            state.bus.emit("connection_changed", state.mode)
        } else if (event_type == "GUILD_CREATE" || event_type == "GUILD_UPDATE") {
            state.upsert_guild(d)
            state.bus.emit("guilds_updated", d.id.tostring())
        } else if (event_type == "USER_GUILD_SETTINGS_UPDATE") {
            Settings.merge(state, d)
        } else if (event_type == "GUILD_EMOJIS_UPDATE") {
            local gid = d.guild_id.tostring()
            if (gid in state.guilds) state.guilds[gid].emojis <- d.emojis
        } else if (event_type == "GUILD_DELETE") {
            if (d != null && "id" in d) {
                local gid = d.id.tostring()
                if (!d.get("unavailable", false)) state.remove_guild(gid)
            }
        } else if (event_type == "CHANNEL_CREATE" || event_type == "CHANNEL_UPDATE") {
            state.upsert_channel(d)
            state.bus.emit("channels_updated", d)
        } else if (event_type == "CHANNEL_DELETE") {
            if (d != null && "id" in d) {
                state.remove_channel(d.id.tostring())
                state.bus.emit("channels_updated", d)
            }
        } else if (event_type == "MESSAGE_CREATE") {
            local added = state.append_message(d)
            if (added) state.bus.emit("message_created", d)
        } else if (event_type == "MESSAGE_UPDATE") {
            local updated = state.update_message(d)
            if (updated != null) state.bus.emit("message_updated", updated)
        } else if (event_type == "MESSAGE_DELETE") {
            if (d != null && "channel_id" in d && "id" in d) {
                if (state.delete_message(d.channel_id, d.id)) {
                    state.bus.emit("message_deleted", d)
                }
            }
        } else if (event_type == "MESSAGE_DELETE_BULK") {
            if (d != null && "channel_id" in d && "ids" in d && typeof(d.ids) == "array") {
                foreach (mid in d.ids) state.delete_message(d.channel_id, mid)
                state.bus.emit("messages_reloaded", d.channel_id.tostring())
            }
        } else if (event_type == "MESSAGE_REACTION_ADD") {
            _handle_reaction_delta(d, 1)
        } else if (event_type == "MESSAGE_REACTION_REMOVE") {
            _handle_reaction_delta(d, -1)
        } else if (event_type == "TYPING_START") {
            if (d != null && "channel_id" in d && "user_id" in d) {
                if ("member" in d && d.member != null && "user" in d.member && d.member.user != null) {
                    state.upsert_user(d.member.user)
                }
                state.set_typing(d.channel_id, d.user_id)
                state.bus.emit("typing_updated", d.channel_id.tostring())
            }
        } else if (event_type == "PRESENCE_UPDATE") {
            if (d != null && "user" in d && d.user != null && "id" in d.user) {
                local uid = d.user.id.tostring()
                state.upsert_user(d.user)
                state.presences[uid] <- {
                    status = ("status" in d && d.status != null) ? d.status : "offline",
                    activities = ("activities" in d && typeof(d.activities) == "array") ? d.activities : [],
                }
                state.bus.emit("presence_updated", uid)
            }
        } else if (event_type == "GUILD_ROLE_CREATE" || event_type == "GUILD_ROLE_UPDATE" || event_type == "GUILD_ROLE_DELETE") {
            local gid = d.guild_id.tostring()
            if (!(gid in state.guilds)) return
            if (!(gid in state.roles)) state.roles[gid] <- {}
            if (event_type == "GUILD_ROLE_DELETE") {
                local rid = d.role_id.tostring()
                if (rid in state.roles[gid]) delete state.roles[gid][rid]
            } else {
                state.roles[gid][d.role.id.tostring()] <- d.role
            }
            state.permissions_changed(gid)
            state.bus.emit("members_updated", gid)
        } else if (event_type == "GUILD_MEMBER_UPDATE" || event_type == "GUILD_MEMBER_ADD" || event_type == "GUILD_MEMBER_REMOVE") {
            local gid = d.guild_id.tostring()
            if (!(gid in state.guilds)) return
            local uid = null
            if (event_type == "GUILD_MEMBER_REMOVE") {
                uid = d.user.id.tostring()
                if (gid in state.members && uid in state.members[gid]) delete state.members[gid][uid]
            } else {
                uid = state.upsert_member(gid, d)
            }
            if (state.me != null && uid == state.me.id.tostring()) state.permissions_changed(gid)
            state.bus.emit("members_updated", gid)
        } else if (event_type == "GUILD_MEMBER_LIST_UPDATE") {
            Roster.update(state, d)
        } else if (event_type == "GUILD_MEMBERS_CHUNK") {
            if (d != null && "guild_id" in d && "members" in d && typeof(d.members) == "array") {
                local gid = d.guild_id.tostring()
                foreach (m in d.members) {
                    local uid = state.upsert_member(gid, m)
                    if (state.me != null && uid == state.me.id.tostring()) state.permissions_changed(gid)
                }
                if ("presences" in d && typeof(d.presences) == "array") {
                    foreach (p in d.presences) {
                        if (p != null && "user" in p && p.user != null && "id" in p.user) {
                            state.presences[p.user.id.tostring()] <- {
                                status = ("status" in p && p.status != null) ? p.status : "offline",
                                activities = ("activities" in p && typeof(p.activities) == "array") ? p.activities : [],
                            }
                        }
                    }
                }
                state.bus.emit("members_updated", gid)
            }
        } else if (event_type == "RELATIONSHIP_ADD" || event_type == "RELATIONSHIP_UPDATE" || event_type == "RELATIONSHIP_REMOVE") {
            state.update_relationship(d, event_type == "RELATIONSHIP_REMOVE")
        } else if (event_type == "CALL_CREATE") {
            foreach (vs in d.get("voice_states", [])) {
                if (vs.get("channel_id", null) == d.channel_id && "user_id" in vs)
                    state.bus.emit("voice_state_update", vs)
            }
        } else if (event_type == "CALL_DELETE") {
            state.bus.emit("call_deleted", d)
        } else if (event_type == "VOICE_STATE_UPDATE") {
            if (d != null && "user_id" in d) {
                if (d.get("guild_id", null) != null) {
                    state.update_voice_member(d.guild_id.tostring(), d)
                    state.bus.emit("channels_updated", d)
                }
                state.bus.emit("voice_state_update", d)
            }
        } else if (event_type == "VOICE_SERVER_UPDATE") {
            state.bus.emit("voice_server_update", d)
        } else if (event_type == "STREAM_CREATE") {
            state.bus.emit("stream_create", d)
        } else if (event_type == "STREAM_SERVER_UPDATE") {
            state.bus.emit("stream_server_update", d)
        } else if (event_type == "STREAM_DELETE") {
            state.bus.emit("stream_delete", d)
        } else if (event_type == "USER_SETTINGS_PROTO_UPDATE") {
            if (d != null && "settings" in d && typeof(d.settings) == "table" && "type" in d.settings && d.settings.type == 1 && "proto" in d.settings) {
                local ordered = parse_guild_order_from_proto(d.settings.proto)
                if (ordered.len() > 0) {
                    state.apply_guild_order(ordered)
                    state.bus.emit("guilds_updated", null)
                }
            }
        } else if (event_type == "USER_UPDATE") {
            if (d != null && "id" in d) {
                state.me = d
                state.upsert_user(d)
                state.bus.emit("me_updated", d)
            }
        }
    }

    function _handle_reaction_delta(d, delta) {
        if (d == null || !("message_id" in d) || !("emoji" in d)) return
        local mid = d.message_id.tostring()
        if (!(mid in state.message_index)) return
        local msg = state.message_index[mid]
        if (!("reactions" in msg) || typeof(msg.reactions) != "array") {
            msg["reactions"] <- []
        }
        local ename = ("name" in d.emoji && d.emoji.name != null) ? d.emoji.name : ""
        local eid = ("id" in d.emoji && d.emoji.id != null) ? d.emoji.id.tostring() : null
        local is_me = (state.me != null && "user_id" in d && d.user_id.tostring() == state.me.id.tostring())

        local found = -1
        foreach (i, r in msg.reactions) {
            local rname = ("name" in r.emoji) ? r.emoji.name : ""
            local rid = ("id" in r.emoji && r.emoji.id != null) ? r.emoji.id.tostring() : null
            if (rname == ename && rid == eid) {
                found = i
                break
            }
        }

        if (found < 0) {
            if (delta < 0) return
            found = msg.reactions.len()
            msg.reactions.append({count = 0, me = false, emoji = d.emoji})
        }
        local reaction = msg.reactions[found]
        local burst = d.get("burst", false) || d.get("type", 0) == 1
        local kind = burst ? "burst" : "normal"
        local counts = reaction.get("count_details", null)
        if (counts == null) counts = {normal = reaction.count, burst = 0}
        counts[kind] <- counts.get(kind, 0) + delta
        reaction.count_details <- counts
        reaction.count += delta
        if (is_me) reaction[burst ? "me_burst" : "me"] <- (delta > 0)
        if (reaction.count <= 0) msg.reactions.remove(found)
        state.bus.emit("message_updated", msg)
    }
}

return {
    DiscordGateway = DiscordGateway,
    GATEWAY_URL = GATEWAY_URL,
    parse_guild_order_from_proto = parse_guild_order_from_proto,
}
