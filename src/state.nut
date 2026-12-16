// src/state.nut — Central reactive state store and EventBus for VDC

local Settings = import("server_settings.nut")
local GLib = import("GLib")

class EventBus {
    _listeners = null

    constructor() {
        _listeners = {}
    }

    function on(event_name, cb) {
        if (!(event_name in _listeners)) {
            _listeners[event_name] <- []
        }
        _listeners[event_name].append(cb)
        return cb
    }

    function off(event_name, cb) {
        if (!(event_name in _listeners)) return
        local arr = _listeners[event_name]
        for (local i = arr.len() - 1; i >= 0; i--) {
            if (arr[i] == cb) arr.remove(i)
        }
    }

    function emit(event_name, payload = null) {
        if (!(event_name in _listeners)) return
        local arr = clone _listeners[event_name]
        foreach (cb in arr) {
            try {
                cb(payload)
            } catch (e) {
                print("[bus] error in '" + event_name + "' handler: " + e + "\n")
            }
        }
    }
}

class AppState {
    bus = null
    config = null
    storage = null

    // Connection state
    mode = "disconnected" // "disconnected", "connecting", "connected", "demo"
    gateway_ping = -1
    session_id = null
    resume_gateway_url = null
    last_seq = null

    // Current user
    me = null
    my_status = "online"
    my_custom_status = ""

    // Normalized caches
    guilds = null          // guild_id -> guild table
    guild_settings = null
    guild_order = null     // array of guild_id
    channels = null        // channel_id -> channel table
    guild_channels = null  // guild_id -> array of channel_id
    dm_channels = null     // array of channel_id (DMs & Group DMs)
    messages = null        // channel_id -> array of message tables (oldest -> newest)
    history_checked = null // successful latest-page reads in this gateway connection
    message_index = null   // message_id -> message table
    users = null           // user_id -> user table
    roster = null
    members = null         // guild_id -> { user_id -> member table }
    roles = null           // guild_id -> { role_id -> role table }
    presences = null       // user_id -> { status, activities }
    typing = null          // channel_id -> { user_id -> expiry_sec }
    read_states = null     // channel_id -> { last_message_id, mention_count, unread }
    relationships = null   // user_id -> relationship
    voice_states = null    // guild_id -> { channel_id -> [user_id, ...] }
    voice_media = null     // guild_id -> user_id -> camera/stream availability
    pins = null            // channel_id -> array of message tables

    // UI selection state
    selected_guild_id = null   // null means Home / DMs
    selected_channel_id = null
    replying_to = null         // message table or null
    editing_message = null     // message table or null
    show_members = true
    search_open = false
    pending_files = null       // array of file paths

    constructor(cfg, local_storage = null) {
        bus = EventBus()
        // Both SQLite and config.json can contain the original layout name.
        if (cfg.get("layout", "official") == "pisschord") cfg.layout = "vdc"
        config = cfg
        storage = local_storage
        show_members = ("show_members" in cfg) ? cfg.show_members : true
        reset_data()
    }

    function reset_data() {
        guilds = {}
        guild_settings = {}
        guild_order = []
        channels = {}
        guild_channels = {}
        dm_channels = []
        messages = {}
        history_checked = {}
        message_index = {}
        users = {}
        roster = null
        members = {}
        roles = {}
        presences = {}
        typing = {}
        read_states = {}
        relationships = {}
        voice_states = {}
        voice_media = {}
        pins = {}
        selected_guild_id = null
        selected_channel_id = null
        replying_to = null
        editing_message = null
        pending_files = []
        bus.emit("data_reset")
    }

    function upsert_user(u) {
        if (u == null || typeof(u) != "table" || !("id" in u)) return null
        local id = u.id.tostring()
        if (id in users) {
            local existing = users[id]
            foreach (k, v in u) {
                if (v != null) existing[k] <- v
            }
            return existing
        }
        users[id] <- u
        return u
    }

    function get_user(user_id) {
        if (user_id == null) return null
        local id = user_id.tostring()
        return (id in users) ? users[id] : null
    }

    function update_relationship(data, remove = false) {
        if (data == null) return
        local user = data.get("user", null)
        if (user != null) upsert_user(user)
        local id = data.get("id", user != null ? user.id : null)
        if (id == null) return
        local uid = id.tostring()
        local hidden = hidden_author(uid)
        if (remove) {
            if (uid in relationships) delete relationships[uid]
        } else {
            local rel = relationships.get(uid, {})
            foreach (k,v in data) rel[k] <- v
            relationships[uid] <- rel
        }
        if (hidden != hidden_author(uid)) bus.emit("relationship_visibility_changed", uid)
    }

    function hidden_author(uid) {
        if (!(uid in relationships)) return false
        local rel = relationships[uid]
        return rel.get("type", 0) == 2 || rel.get("user_ignored", false)
    }

    function get_display_name(user_id, guild_id = null, user = null) {
        local id = user_id != null ? user_id.tostring() : ""
        if (guild_id != null && guild_id in members && id in members[guild_id]) {
            local m = members[guild_id][id]
            if ("nick" in m && m.nick != null && m.nick != "") return m.nick
        }
        local u = user != null ? user : get_user(id)
        if (u != null) {
            if ("global_name" in u && u.global_name != null && u.global_name != "") return u.global_name
            if ("username" in u && u.username != null) return u.username
        }
        return "Unknown"
    }

    function get_role_color_hex(user_id, guild_id) {
        if (guild_id == null || !(guild_id in members) || !(guild_id in roles)) return null
        local id = user_id.tostring()
        if (!(id in members[guild_id])) return null
        local m = members[guild_id][id]
        if (!("roles" in m) || typeof(m.roles) != "array") return null
        local best_pos = -1
        local best_color = 0, best_id = null
        local g_roles = roles[guild_id]
        foreach (rid in m.roles) {
            local rkey = rid.tostring()
            if (rkey in g_roles) {
                local r = g_roles[rkey]
                local colors = r.get("colors", null)
                local c = typeof(colors) == "table" ? colors.get("primary_color", null) : null
                if (c == null) c = r.get("color", 0)
                if (typeof(c) != "integer" || c <= 0 || c > 0xffffff) continue
                local p = ("position" in r && r.position != null) ? r.position : 0
                // For equal positions the older (smaller) role ID ranks higher.
                if (p > best_pos || (p == best_pos && best_id != null &&
                    (rkey.len() < best_id.len() || (rkey.len() == best_id.len() && rkey < best_id)))) {
                    best_pos = p
                    best_color = c
                    best_id = rkey
                }
            }
        }
        if (best_color == 0) return null
        return format("#%06x", best_color)
    }

    function get_presence(user_id) {
        if (user_id == null) return { status = "offline", activities = [] }
        local id = user_id.tostring()
        if (me != null && "id" in me && me.id.tostring() == id) {
            local acts = []
            if (my_custom_status != "") {
                acts.append({ type = 4, state = my_custom_status })
            }
            return { status = my_status, activities = acts }
        }
        if (id in presences) return presences[id]
        return { status = "offline", activities = [] }
    }

    // READY, member chunks and message authors use different member shapes.
    function upsert_member(gid, member) {
        if (typeof(member) != "table") return null
        local user = ("user" in member) ? upsert_user(member.user) : null
        local id = user != null ? user.id : (("user_id" in member) ? member.user_id : null)
        if (id == null) return null
        local uid = id.tostring()
        if (!(gid in members)) members[gid] <- {}
        local merged = (uid in members[gid]) ? clone members[gid][uid] : {}
        foreach (k, v in member) merged[k] <- v
        merged["user"] <- get_user(uid)
        members[gid][uid] <- merged
        return uid
    }

    function set_voice_members(gid, states) {
        voice_states[gid] <- {}
        voice_media[gid] <- {}
        if (typeof states == "array") foreach (vs in states) update_voice_member(gid, vs)
    }

    function update_voice_member(gid, vs) {
        if (vs == null || vs.get("user_id", null) == null) return
        if (!(gid in voice_states)) voice_states[gid] <- {}
        if (!(gid in voice_media)) voice_media[gid] <- {}
        local uid = vs.user_id.tostring()
        local old = voice_media[gid].get(uid, null)
        if (old != null && old.channel in voice_states[gid]) {
            local people = voice_states[gid][old.channel]
            local index = people.find(uid)
            if (index != null) people.remove(index)
            delete voice_media[gid][uid]
        }
        if (vs.get("channel_id", null) == null) return
        local cid = vs.channel_id.tostring()
        if (!(cid in voice_states[gid])) voice_states[gid][cid] <- []
        voice_states[gid][cid].append(uid)
        voice_media[gid][uid] <- {channel=cid, camera=vs.get("self_video", false), screen=vs.get("self_stream", false)}
        if ("member" in vs && vs.member != null) upsert_member(gid, vs.member)
    }

    function upsert_guild(g) {
        if (g == null || !("id" in g)) return
        // Discord User Gateway v10 nests guild metadata under g.properties
        if ("properties" in g && typeof(g.properties) == "table") {
            foreach (pk, pv in g.properties) {
                if (!(pk in g) || g[pk] == null) g[pk] <- pv
            }
        }
        local gid = g.id.tostring()
        local is_new = !(gid in guilds)
        if (is_new) {
            guilds[gid] <- g
            guild_order.append(gid)
        } else {
            foreach (k, v in g) {
                guilds[gid][k] <- v
            }
        }

        if ("roles" in g && typeof(g.roles) == "array") {
            // A full role list replaces the previous snapshot, including deleted roles.
            roles[gid] <- {}
            foreach (r in g.roles) {
                if (r != null && "id" in r) {
                    roles[gid][r.id.tostring()] <- r
                }
            }
        }

        if ("channels" in g && typeof(g.channels) == "array") {
            guild_channels[gid] <- []
            foreach (ch in g.channels) {
                if (ch != null && "id" in ch) {
                    ch["guild_id"] <- gid
                    upsert_channel(ch)
                }
            }
        }

        if ("members" in g && typeof(g.members) == "array") {
            foreach (m in g.members) upsert_member(gid, m)
        }

        if ("presences" in g && typeof(g.presences) == "array") {
            foreach (p in g.presences) {
                if (p != null && "user" in p && p.user != null && "id" in p.user) {
                    presences[p.user.id.tostring()] <- {
                        status = ("status" in p && p.status != null) ? p.status : "offline",
                        activities = ("activities" in p && typeof(p.activities) == "array") ? p.activities : [],
                    }
                }
            }
        }

        if ("voice_states" in g && typeof(g.voice_states) == "array") {
            set_voice_members(gid, g.voice_states)
        }
    }

    function remove_guild(gid) {
        if (!(gid in guilds)) return
        foreach (cid in guild_channels.get(gid, [])) {
            foreach (msg in messages.get(cid, [])) {
                local mid = msg.id.tostring()
                if (mid in message_index) delete message_index[mid]
            }
            foreach (cache in [channels, messages, read_states, typing, history_checked, pins])
                if (cid in cache) delete cache[cid]
        }
        foreach (cache in [guilds, guild_channels, guild_settings, roles, members, voice_states, voice_media])
            if (gid in cache) delete cache[gid]
        local index = guild_order.find(gid)
        if (index != null) guild_order.remove(index)
        bus.emit("guild_removed", gid)
        bus.emit("guilds_updated", gid)
    }

    // Reorder guild_order to match Discord's official user_settings_proto / guild_positions order.
    // Newly joined guilds not yet in ordered_ids appear at the top, matching the official client.
    function apply_guild_order(ordered_ids) {
        if (ordered_ids == null || typeof(ordered_ids) != "array" || ordered_ids.len() == 0) return
        local known = {}
        foreach (gid in ordered_ids) known[gid.tostring()] <- true

        local next_order = []
        // Unlisted (newly joined) guilds first
        foreach (gid in guild_order) {
            if (!(gid in known) && (gid in guilds)) {
                next_order.append(gid)
            }
        }
        // Then guilds in exact Discord folder/position order
        local added = {}
        foreach (gid in ordered_ids) {
            local s = gid.tostring()
            if ((s in guilds) && !(s in added)) {
                added[s] <- true
                next_order.append(s)
            }
        }
        guild_order = next_order
    }

    function upsert_channel(ch) {
        if (ch == null || !("id" in ch)) return
        local cid = ch.id.tostring()
        if (cid in channels) {
            foreach (k, v in ch) {
                channels[cid][k] <- v
            }
        } else {
            channels[cid] <- ch
        }

        local ctype = ("type" in ch && ch.type != null) ? ch.type : 0
        if (ctype == 1 || ctype == 3) {
            // DM or Group DM: resolve recipient_ids against state.users when recipients isn't inline
            if ("recipients" in ch && typeof(ch.recipients) == "array") {
                foreach (u in ch.recipients) upsert_user(u)
            } else if ("recipient_ids" in ch && typeof(ch.recipient_ids) == "array") {
                local resolved = []
                foreach (rid in ch.recipient_ids) {
                    local u = get_user(rid)
                    if (u != null) resolved.append(u)
                }
                channels[cid]["recipients"] <- resolved
            }
            local found = false
            foreach (existing in dm_channels) {
                if (existing == cid) { found = true; break }
            }
            if (!found) dm_channels.append(cid)
        } else if ("guild_id" in ch && ch.guild_id != null) {
            local gid = ch.guild_id.tostring()
            if (!(gid in guild_channels)) guild_channels[gid] <- []
            local found = false
            foreach (existing in guild_channels[gid]) {
                if (existing == cid) { found = true; break }
            }
            if (!found) guild_channels[gid].append(cid)
        }
    }

    function remove_channel(cid) {
        if (cid == null) return
        local id = cid.tostring()
        if (id in history_checked) delete history_checked[id]
        if (id in channels) {
            local ch = channels[id]
            if ("guild_id" in ch && ch.guild_id != null) {
                local gid = ch.guild_id.tostring()
                if (gid in guild_channels) {
                    local arr = guild_channels[gid]
                    for (local i = arr.len() - 1; i >= 0; i--) {
                        if (arr[i] == id) arr.remove(i)
                    }
                }
            }
            delete channels[id]
        }
        for (local i = dm_channels.len() - 1; i >= 0; i--) {
            if (dm_channels[i] == id) dm_channels.remove(i)
        }
    }

    function history_is_current(cid) {
        if (!(cid in history_checked) || !(cid in channels) || !(cid in messages)) return false
        local check = history_checked[cid]
        return GLib.get_monotonic_time() - check.at < 60000000 &&
            channels[cid].get("last_message_id", null) == check.last
    }

    function set_channel_messages(channel_id, msg_list, prepend = false) {
        local cid = channel_id.tostring()
        if (!(cid in messages)) messages[cid] <- []
        local gid = channels.get(cid, {}).get("guild_id", null)
        local learned_members = false

        // Discord REST returns newest-first; normalize to oldest-first
        local ordered = []
        for (local i = msg_list.len() - 1; i >= 0; i--) {
            local m = msg_list[i]
            if (m != null && "id" in m) {
                if ("author" in m && m.author != null) upsert_user(m.author)
                // History often omits guild_id. Use its channel and fill only
                // missing memberships, keeping newer gateway data authoritative.
                if (gid != null && typeof(m.get("member", null)) == "table" &&
                    m.get("author", null) != null && "id" in m.author &&
                    typeof(m.member.get("roles", null)) == "array") {
                    local uid = m.author.id.tostring()
                    local known = members.get(gid, {}).get(uid, {})
                    if (typeof(known.get("roles", null)) != "array") {
                        local member = clone m.member
                        member.user <- m.author
                        upsert_member(gid, member)
                        learned_members = true
                    }
                }
                if ("mentions" in m && typeof(m.mentions) == "array") {
                    foreach (mu in m.mentions) upsert_user(mu)
                }
                message_index[m.id.tostring()] <- m
                ordered.append(m)
            }
        }

        if (learned_members) bus.emit("members_updated", gid)
        if (prepend) {
            local existing_ids = {}
            foreach (m in messages[cid]) existing_ids[m.id.tostring()] <- true
            local merged = []
            foreach (m in ordered) {
                if (!(m.id.tostring() in existing_ids)) merged.append(m)
            }
            foreach (m in messages[cid]) merged.append(m)
            messages[cid] <- merged
        } else {
            messages[cid] <- ordered
            if (mode == "connected" && cid in channels) {
                history_checked[cid] <- {at=GLib.get_monotonic_time(), last=channels[cid].get("last_message_id", null)}
            }
        }

        if (storage != null && mode == "connected") {
            local st = storage
            local batch = ordered
            sqgi.timeout_add(100, function() {
                st.save_messages_batch(batch)
                return false
            })
        }
    }

    function hydrate_channel_from_storage(channel_id, limit = 50) {
        if (storage == null || channel_id == null) return false
        local cid = channel_id.tostring()
        if (cid in messages && (messages[cid].len() > 0 || cid in history_checked)) return false
        local cached = storage.load_channel_messages(cid, limit)
        if (cached.len() == 0) return false
        messages[cid] <- cached
        foreach (m in cached) {
            if ("id" in m) message_index[m.id.tostring()] <- m
            if ("author" in m && m.author != null) upsert_user(m.author)
        }
        return true
    }

    function append_message(msg) {
        if (msg == null || !("id" in msg) || !("channel_id" in msg)) return false
        local cid = msg.channel_id.tostring()
        local mid = msg.id.tostring()
        if ("author" in msg && msg.author != null) upsert_user(msg.author)
        if ("mentions" in msg && typeof(msg.mentions) == "array") {
            foreach (mu in msg.mentions) upsert_user(mu)
        }
        local gid = msg.get("guild_id", channels.get(cid, {}).get("guild_id", null))
        if (gid != null && typeof(msg.get("member", null)) == "table" && msg.get("author", null) != null) {
            gid = gid.tostring()
            local uid = msg.author.id.tostring()
            local previous = get_role_color_hex(uid, gid)
            local mem = clone msg.member
            mem["user"] <- msg.author
            upsert_member(gid, mem)
            if (get_role_color_hex(uid, gid) != previous) bus.emit("members_updated", gid)
        }

        if (!(cid in messages)) messages[cid] <- []
        // Avoid duplicates
        if (mid in message_index) {
            update_message(msg)
            return false
        }
        messages[cid].append(msg)
        message_index[mid] <- msg

        // Update channel last_message_id
        if (cid in channels) {
            channels[cid]["last_message_id"] <- mid
            if (cid in history_checked) history_checked[cid].last = mid
        }

        // Unread tracking if not currently viewing this channel
        local from_me = (me != null && "author" in msg && msg.author != null && msg.author.id.tostring() == me.id.tostring())
        local hidden = msg.get("author", null) != null && hidden_author(msg.author.id.tostring())
        if (!from_me && !hidden && selected_channel_id != cid) {
            if (!(cid in read_states)) {
                read_states[cid] <- { last_message_id = null, mention_count = 0, unread = true }
            }
            read_states[cid].unread <- true
            // Check mention
            local mentioned = false
            if ("mention_everyone" in msg && msg.mention_everyone) mentioned = true
            if (!mentioned && me != null && "mentions" in msg && typeof(msg.mentions) == "array") {
                foreach (u in msg.mentions) {
                    if (u != null && "id" in u && u.id.tostring() == me.id.tostring()) {
                        mentioned = true
                        break
                    }
                }
            }
            if (mentioned) {
                read_states[cid].mention_count <- read_states[cid].mention_count + 1
            }
        }

        // Clear typing for this user
        if (cid in typing && "author" in msg && msg.author != null) {
            local uid = msg.author.id.tostring()
            if (uid in typing[cid]) delete typing[cid][uid]
        }

        if (storage != null && mode == "connected") {
            storage.save_message(msg)
        }

        return true
    }

    function update_message(patch) {
        if (patch == null || !("id" in patch)) return null
        local mid = patch.id.tostring()
        if (mid in message_index) {
            local target = message_index[mid]
            foreach (k, v in patch) {
                target[k] <- v
            }
            if (storage != null && mode == "connected") {
                storage.save_message(target)
            }
            return target
        }
        return null
    }

    function delete_message(channel_id, message_id) {
        local cid = channel_id.tostring()
        local mid = message_id.tostring()
        if (mid in message_index) delete message_index[mid]
        if (storage != null && mode == "connected") {
            storage.delete_message(mid)
        }
        if (cid in messages) {
            local arr = messages[cid]
            for (local i = arr.len() - 1; i >= 0; i--) {
                if (arr[i].id.tostring() == mid) {
                    arr.remove(i)
                    return true
                }
            }
        }
        return false
    }

    function mark_channel_read(channel_id) {
        if (channel_id == null) return
        local cid = channel_id.tostring()
        local last_id = null
        if (cid in channels && "last_message_id" in channels[cid]) {
            last_id = channels[cid].last_message_id
        }
        if (cid in messages && messages[cid].len() > 0) {
            last_id = messages[cid][messages[cid].len() - 1].id.tostring()
        }
        if (cid in read_states && !read_states[cid].get("unread", false) &&
                read_states[cid].get("mention_count", 0) == 0 &&
                read_states[cid].get("last_message_id", null) == last_id) return
        read_states[cid] <- {
            last_message_id = last_id,
            mention_count = 0,
            unread = false,
        }
        if (storage != null && mode == "connected") {
            storage.save_read_state(cid, read_states[cid])
        }
    }

    function is_channel_unread(channel_id) {
        local cid = channel_id.tostring()
        if (cid in read_states) {
            return read_states[cid].unread || read_states[cid].mention_count > 0
        }
        return false
    }

    function get_channel_mentions(channel_id) {
        local cid = channel_id.tostring()
        if (cid in read_states) return read_states[cid].mention_count
        return 0
    }

    function get_guild_unread_info(guild_id) {
        local unread = false
        local mentions = 0
        if (guild_id in guild_channels) {
            foreach (cid in guild_channels[guild_id]) {
                if (is_channel_unread(cid)) unread = true
                mentions += get_channel_mentions(cid)
            }
        }
        if (unread && Settings.muted(guild_settings.get(guild_id, null))) unread = false
        return { unread = unread, mentions = mentions }
    }

    function set_typing(channel_id, user_id) {
        local cid = channel_id.tostring()
        local uid = user_id.tostring()
        if (me != null && me.id.tostring() == uid) return
        if (!(cid in typing)) typing[cid] <- {}
        typing[cid][uid] <- GLib.get_monotonic_time() + 9000000 // 9 seconds in microseconds
    }

    function get_typing_users(channel_id) {
        local cid = channel_id.tostring()
        if (!(cid in typing)) return []
        local now = GLib.get_monotonic_time()
        local active = []
        local expired = []
        foreach (uid, exp in typing[cid]) {
            if (exp > now) active.append(uid)
            else expired.append(uid)
        }
        foreach (uid in expired) delete typing[cid][uid]
        return active
    }

    function get_channel_display_name(ch) {
        if (ch == null) return ""
        local ctype = ("type" in ch && ch.type != null) ? ch.type : 0
        if (ctype == 1) {
            // DM
            if ("recipients" in ch && typeof(ch.recipients) == "array" && ch.recipients.len() > 0) {
                local r = ch.recipients[0]
                if ("global_name" in r && r.global_name != null && r.global_name != "") return r.global_name
                if ("username" in r && r.username != null) return r.username
            }
            return "Direct Message"
        }
        if (ctype == 3) {
            // Group DM
            if ("name" in ch && ch.name != null && ch.name != "") return ch.name
            if ("recipients" in ch && typeof(ch.recipients) == "array") {
                local names = []
                foreach (r in ch.recipients) {
                    names.append(("global_name" in r && r.global_name != null) ? r.global_name : r.username)
                }
                if (names.len() > 0) {
                    local s = ""
                    foreach (i, n in names) {
                        if (i > 0) s += ", "
                        s += n
                    }
                    return s
                }
            }
            return "Group DM"
        }
        return ("name" in ch && ch.name != null) ? ch.name : "channel"
    }

    // Return DM channel IDs sorted by most recent activity (last_message_id, fallback id) descending
    function get_sorted_dm_channels() {
        local list = clone dm_channels
        local chs = channels
        local snowflake_key = function(cid) {
            if (cid in chs) {
                local ch = chs[cid]
                if ("last_message_id" in ch && ch.last_message_id != null && ch.last_message_id.tostring() != "") {
                    return ch.last_message_id.tostring()
                }
            }
            return cid.tostring()
        }
        list.sort(function(a, b) {
            local ka = snowflake_key(a)
            local kb = snowflake_key(b)
            if (ka.len() != kb.len()) return kb.len() <=> ka.len()
            return kb <=> ka
        })
        return list
    }

    // Collect mentionable users (and roles) for autocomplete / resolution in the current channel
    function get_mention_candidates(query, guild_id = null, channel_id = null) {
        local q = (query != null) ? query.tolower() : ""
        local out = []
        local seen_uid = {}

        local add_user = function(u, gid) {
            if (u == null || !("id" in u)) return
            local uid = u.id.tostring()
            if (uid in seen_uid) return
            seen_uid[uid] <- true
            local uname = ("username" in u && u.username != null) ? u.username : ""
            local dname = get_display_name(uid, gid)
            if (q == "" || uname.tolower().find(q) != null || dname.tolower().find(q) != null) {
                out.append({
                    kind = "user",
                    id = uid,
                    user = u,
                    display = dname,
                    username = uname,
                    insert_text = "@" + (uname.len() > 0 ? uname : dname),
                    token = "<@" + uid + ">",
                })
            }
        }

        // 1. Recent authors in this channel (most likely people you want to ping!)
        if (channel_id != null && channel_id in messages) {
            local arr = messages[channel_id]
            for (local i = arr.len() - 1; i >= 0; i--) {
                local m = arr[i]
                if ("author" in m && m.author != null) add_user(m.author, guild_id)
            }
        }

        // 2. DM recipients
        if (channel_id != null && channel_id in channels) {
            local ch = channels[channel_id]
            if ("recipients" in ch && typeof(ch.recipients) == "array") {
                foreach (r in ch.recipients) add_user(r, null)
            }
        }

        // 3. Guild members
        if (guild_id != null && guild_id in members) {
            foreach (uid, mem in members[guild_id]) {
                local u = ("user" in mem && mem.user != null) ? mem.user : get_user(uid)
                add_user(u, guild_id)
            }
        }

        // 4. Guild roles + @everyone / @here
        if (guild_id != null) {
            if (q == "" || "everyone".find(q) == 0) {
                out.append({ kind = "special", id = "everyone", display = "everyone", username = "Notify everyone", insert_text = "@everyone", token = "@everyone" })
            }
            if (q == "" || "here".find(q) == 0) {
                out.append({ kind = "special", id = "here", display = "here", username = "Notify online members", insert_text = "@here", token = "@here" })
            }
            if (guild_id in roles) {
                foreach (rid, r in roles[guild_id]) {
                    if (r == null || !("name" in r) || r.name == "@everyone") continue
                    if (q == "" || r.name.tolower().find(q) != null) {
                        out.append({
                            kind = "role",
                            id = rid,
                            display = r.name,
                            username = "Role",
                            insert_text = "@" + r.name,
                            token = "<@&" + rid + ">",
                        })
                    }
                }
            }
        }

        return out
    }

    function _parse_perm_bits(val) {
        if (val == null) return 0
        if (typeof(val) == "integer") return val
        try {
            local s = val.tostring()
            if (s.len() == 0) return 0
            return s.tointeger()
        } catch (e) {
            return 0
        }
    }

    function permissions_changed(gid) {
        // A gateway update supersedes the initial computed permission snapshot.
        if (gid in guilds && "permissions" in guilds[gid]) delete guilds[gid].permissions
        bus.emit("permissions_updated", gid)
    }

    function my_role_ids(gid) {
        if (me == null || !("id" in me) || !(gid in members)) return null
        local uid = me.id.tostring()
        if (!(uid in members[gid])) return null
        local m = members[gid][uid]
        return ("roles" in m && typeof(m.roles) == "array") ? m.roles : null
    }

    function missing_roles(gid) {
        if (!(gid in roles)) return true
        local by_id = roles[gid]
        local missing = function(key) {
            return !(key in by_id) || !("permissions" in by_id[key]) || by_id[key].permissions == null
        }
        if (missing(gid)) return true
        local ids = my_role_ids(gid)
        if (ids != null) {
            foreach (id in ids) {
                if (missing(id.tostring())) return true
            }
        }
        return false
    }

    function owns_guild(gid) {
        if (me == null || me.get("id", null) == null || !(gid in guilds)) return false
        local g = guilds[gid]
        if (g.get("owner_id", null) != null) return g.owner_id.tostring() == me.id.tostring()
        return g.get("owner", false) == true
    }

    function get_guild_permissions(guild_id) {
        if (guild_id == null || me == null || !("id" in me)) return 0
        local gid = guild_id.tostring()
        if (!(gid in guilds)) return 0
        local g = guilds[gid]
        if (owns_guild(gid)) return -1

        // Partial guilds can carry the current user's computed permissions.
        local ids = my_role_ids(gid)
        if ("permissions" in g && g.permissions != null && (ids == null || missing_roles(gid))) {
            return _parse_perm_bits(g.permissions)
        }
        if (!(gid in roles)) return 0
        local by_id = roles[gid]
        local perms = 0
        if (gid in by_id && "permissions" in by_id[gid]) {
            perms = _parse_perm_bits(by_id[gid].permissions)
        }
        if (ids != null) {
            foreach (rid in ids) {
                local key = rid.tostring()
                if (key in by_id && "permissions" in by_id[key]) {
                    perms = perms | _parse_perm_bits(by_id[key].permissions)
                }
            }
        }
        return perms
    }

    // Apply @everyone, all matching roles together, then the individual member.
    function _channel_permissions(gid, ch) {
        if (!(gid in guilds) || me == null || !("id" in me)) return 0
        local perms = get_guild_permissions(gid)
        if ((perms & 8) != 0) return -1 // Administrator bypasses channel overwrites
        if (ch == null || !("permission_overwrites" in ch) || typeof(ch.permission_overwrites) != "array") return perms
        local role_set = {}
        local ids = my_role_ids(gid)
        if (ids != null) {
            foreach (rid in ids) role_set[rid.tostring()] <- true
        }
        local uid = me.id.tostring()
        local allow = [0, 0, 0], deny = [0, 0, 0]
        foreach (ow in ch.permission_overwrites) {
            if (ow == null || !("id" in ow)) continue
            local id = ow.id.tostring()
            local level = (id == gid) ? 0 : (id == uid ? 2 : (id in role_set ? 1 : -1))
            if (level < 0) continue
            if ("allow" in ow) allow[level] = allow[level] | _parse_perm_bits(ow.allow)
            if ("deny" in ow) deny[level] = deny[level] | _parse_perm_bits(ow.deny)
        }
        for (local i = 0; i < 3; i++) perms = (perms & (~deny[i])) | allow[i]
        return perms
    }

    function can_view_channel(ch, guild_id = null) {
        if (ch == null) return false
        if ("type" in ch && (ch.type == 1 || ch.type == 3)) return true
        if (me == null || !("id" in me)) return true
        if (guild_id == null && "guild_id" in ch) guild_id = ch.guild_id
        if (guild_id == null) return true
        local gid = guild_id.tostring()
        // Keep the sidebar usable while waiting for the initial role list.
        if (!(gid in guilds) || !(gid in roles) || roles[gid].len() == 0) return true
        return (_channel_permissions(gid, ch) & 1024) != 0
    }

    function can_manage_guild(guild_id) {
        return (get_guild_permissions(guild_id) & (8 | 32)) != 0
    }

    function can_manage_channels(guild_id, ch = null) {
        if (guild_id == null) return false
        return (_channel_permissions(guild_id.tostring(), ch) & 16) != 0
    }

    function can_edit_channel(cid) {
        if (cid == null || !(cid in channels)) return false
        local ch = channels[cid]
        return "guild_id" in ch && can_view_channel(ch) && can_manage_channels(ch.guild_id, ch)
    }

    function can_categorize(ch) {
        return "type" in ch && [0, 2, 5, 13, 15, 16].find(ch.type) != null
    }

    // A null parent means the top level of this server.
    function can_place_channel(gid, parent_id) {
        if (parent_id == null) return can_manage_channels(gid)
        if (!(parent_id in channels)) return false
        local cat = channels[parent_id]
        return "guild_id" in cat && cat.guild_id != null && cat.guild_id.tostring() == gid &&
            "type" in cat && cat.type == 4 && can_edit_channel(parent_id)
    }

    function can_sync_category(ch, parent_id) {
        if (parent_id == null || !("guild_id" in ch) || !can_place_channel(ch.guild_id, parent_id)) return false
        local cat = channels[parent_id]
        return (_channel_permissions(ch.guild_id, ch) & 268435456) != 0 &&
            "permission_overwrites" in cat && typeof(cat.permission_overwrites) == "array"
    }

    function channel_order(a, b) {
        local pa = ("position" in a && a.position != null) ? a.position : 0
        local pb = ("position" in b && b.position != null) ? b.position : 0
        if (pa != pb) return pa <=> pb
        local sa = a.id.tostring(), sb = b.id.tostring()
        if (sa.len() != sb.len()) return sa.len() <=> sb.len()
        return sa <=> sb
    }

    function channel_categories(gid) {
        local cats = []
        if (gid != null && gid in guild_channels) {
            foreach (cid in guild_channels[gid]) {
                if (!(cid in channels)) continue
                local ch = channels[cid]
                if ("type" in ch && ch.type == 4) cats.append(ch)
            }
        }
        cats.sort(channel_order)
        return cats
    }

    // Return viewable text/announcement channel IDs in official Discord sidebar order
    function get_viewable_text_channels(guild_id) {
        local out = []
        if (guild_id == null || !(guild_id in guild_channels)) return out
        local cids = guild_channels[guild_id]
        local cats = channel_categories(guild_id)
        local cat_ids = {}
        local uncat = []
        local by_parent = {}

        foreach (cat in cats) cat_ids[cat.id.tostring()] <- true
        foreach (cid in cids) {
            if (!(cid in channels)) continue
            local ch = channels[cid]
            local t = ("type" in ch && ch.type != null) ? ch.type : 0
            if (t != 0 && t != 5) continue
            if (!can_view_channel(ch, guild_id) || !Settings.visible(this, guild_id, ch)) continue
            local pid = ("parent_id" in ch && ch.parent_id != null) ? ch.parent_id.tostring() : null
            if (pid == null || !(pid in cat_ids)) uncat.append(ch)
            else {
                if (!(pid in by_parent)) by_parent[pid] <- []
                by_parent[pid].append(ch)
            }
        }

        uncat.sort(channel_order)
        foreach (ch in uncat) out.append(ch.id.tostring())
        foreach (cat in cats) {
            local cid = cat.id.tostring()
            if (cid in by_parent) {
                by_parent[cid].sort(channel_order)
                foreach (ch in by_parent[cid]) out.append(ch.id.tostring())
            }
        }
        return out
    }

    // Convert outgoing @username / @displayname / @role / #channel into real Discord <@id> / <@&id> / <#id> pings
    function resolve_outgoing_mentions(text, guild_id = null, channel_id = null) {
        if (text == null || text.len() == 0) return text

        // Build lookup maps (lowercased) for users, roles, and channels
        local user_map = {}
        local add_u = function(u, gid) {
            if (u == null || !("id" in u)) return
            local uid = u.id.tostring()
            local ping = "<@" + uid + ">"
            if ("username" in u && u.username != null && u.username != "") {
                user_map[u.username.tolower()] <- ping
            }
            if ("global_name" in u && u.global_name != null && u.global_name != "") {
                local gn = u.global_name.tolower()
                if (gn.find(" ") == null && !(gn in user_map)) user_map[gn] <- ping
            }
            if (gid != null && gid in members && uid in members[gid]) {
                local m = members[gid][uid]
                if ("nick" in m && m.nick != null && m.nick != "") {
                    local nk = m.nick.tolower()
                    if (nk.find(" ") == null && !(nk in user_map)) user_map[nk] <- ping
                }
            }
        }

        if (channel_id != null && channel_id in messages) {
            foreach (m in messages[channel_id]) {
                if ("author" in m && m.author != null) add_u(m.author, guild_id)
            }
        }
        if (channel_id != null && channel_id in channels) {
            local ch = channels[channel_id]
            if ("recipients" in ch && typeof(ch.recipients) == "array") {
                foreach (r in ch.recipients) add_u(r, null)
            }
        }
        if (guild_id != null && guild_id in members) {
            foreach (uid, mem in members[guild_id]) {
                local u = ("user" in mem && mem.user != null) ? mem.user : get_user(uid)
                add_u(u, guild_id)
            }
        }
        // Fallback: any cached user
        foreach (uid, u in users) {
            if ("username" in u && u.username != null && u.username != "") {
                local un = u.username.tolower()
                if (!(un in user_map)) user_map[un] <- "<@" + uid + ">"
            }
        }

        local role_map = {}
        if (guild_id != null && guild_id in roles) {
            foreach (rid, r in roles[guild_id]) {
                if (r != null && "name" in r && r.name != null && r.name != "@everyone") {
                    role_map[r.name.tolower()] <- "<@&" + rid + ">"
                }
            }
        }

        local chan_map = {}
        if (guild_id != null && guild_id in guild_channels) {
            foreach (cid in guild_channels[guild_id]) {
                if (cid in channels && "name" in channels[cid] && channels[cid].name != null) {
                    chan_map[channels[cid].name.tolower()] <- "<#" + cid + ">"
                }
            }
        }

        local is_word_char = function(c) {
            return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                   (c >= '0' && c <= '9') || c == '_' || c == '.' || c == '-'
        }

        local out = ""
        local i = 0
        local n = text.len()
        local in_code = false
        while (i < n) {
            local ch = text[i]
            if (ch == '`') {
                in_code = !in_code
                out += "`"
                i++
                continue
            }
            if (!in_code && (ch == '@' || ch == '#') && (i == 0 || text[i - 1] == ' ' || text[i - 1] == '\n' || text[i - 1] == '\t' || text[i - 1] == '(')) {
                local j = i + 1
                while (j < n && is_word_char(text[j])) j++
                if (j > i + 1) {
                    local name = text.slice(i + 1, j).tolower()
                    if (ch == '@') {
                        if (name == "everyone" || name == "here") {
                            out += text.slice(i, j)
                            i = j
                            continue
                        }
                        if (name in user_map) {
                            out += user_map[name]
                            i = j
                            continue
                        }
                        if (name in role_map) {
                            out += role_map[name]
                            i = j
                            continue
                        }
                    } else if (ch == '#' && name in chan_map) {
                        out += chan_map[name]
                        i = j
                        continue
                    }
                }
            }
            out += text.slice(i, i + 1)
            i++
        }
        return out
    }

    function select_guild(guild_id) {
        selected_guild_id = guild_id
        replying_to = null
        editing_message = null
        bus.emit("guild_selected", guild_id)
    }

    function select_channel(channel_id) {
        selected_channel_id = channel_id
        replying_to = null
        editing_message = null
        if (channel_id != null) {
            mark_channel_read(channel_id)
        }
        bus.emit("channel_selected", channel_id)
    }
}

return {
    EventBus = EventBus,
    AppState = AppState,
}
