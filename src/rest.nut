// src/rest.nut — Discord REST API v10 Client using libsoup 3.0

local GLib = import("GLib")
local Gio  = import("Gio")
local Soup = import("Soup", "3.0")

local API_BASE = "https://discord.com/api/v10"
local BOT_USER_AGENT  = "DiscordBot (https://github.com/supercamel/vdc, 0.1.5) VDC/0.1.5"
local USER_USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

class DiscordRest {
    session = null
    token = ""
    auth_type = "user" // "user" or "bot"

    constructor() {
        session = Soup.Session.new()
        session.set_user_agent(USER_USER_AGENT)
    }

    function set_auth(tok, mode = "user") {
        token = tok != null ? tok : ""
        auth_type = mode != null ? mode : "user"
        session.set_user_agent(auth_type == "bot" ? BOT_USER_AGENT : USER_USER_AGENT)
    }

    function _auth_header() {
        if (auth_type == "bot") return "Bot " + token
        return token
    }

    async function request(method, path, body_table = null, retry_count = 0, require_auth = true) {
        if (require_auth && token == "") throw "Not authenticated"
        local url = (path.find("http") == 0) ? path : (API_BASE + path)
        local msg = Soup.Message.new(method, url)
        local headers = msg.get_request_headers()
        if (require_auth) {
            headers.append("Authorization", _auth_header())
        }
        headers.append("Accept", "application/json")

        if (body_table != null) {
            local json_str = sqgi.json.stringify(body_table)
            local bytes = GLib.Bytes.new(json_str)
            msg.set_request_body_from_bytes("application/json", bytes)
        }

        local resp_bytes = await session.send_and_read_async(msg, GLib.PRIORITY_DEFAULT)
        local status = msg.get_status()
        local raw = resp_bytes != null ? resp_bytes.get_data() : ""

        // Handle rate limits (HTTP 429)
        if (status == 429 && retry_count < 3) {
            local delay_ms = 1500
            try {
                local err_obj = sqgi.json.parse(raw)
                if (typeof(err_obj) == "table" && "retry_after" in err_obj) {
                    delay_ms = (err_obj.retry_after * 1000.0).tointeger() + 150
                }
            } catch (e) {}
            if (delay_ms > 15000) delay_ms = 15000
            await sqgi.sleep(delay_ms)
            return await request(method, path, body_table, retry_count + 1, require_auth)
        }

        if (status == 204 || raw == null || raw.len() == 0) {
            if (status >= 200 && status < 300) return null
            throw format("HTTP %d on %s %s", status, method, path)
        }

        local parsed = null
        try {
            parsed = sqgi.json.parse(raw)
        } catch (e) {
            if (status >= 200 && status < 300) return raw
            throw format("HTTP %d: %s", status, raw)
        }

        // Let the login screen handle challenges without treating other errors as success.
        if (!require_auth && path == "/auth/login" && status == 400 && typeof(parsed) == "table" &&
            ("captcha_key" in parsed || parsed.get("mfa", false) == true)) {
            return parsed
        }

        if (status < 200 || status >= 300) {
            if (require_auth && typeof(parsed) == "table" && typeof(parsed.get("mfa", null)) == "table")
                throw "Discord requires extra verification for this action. Use the official Discord client."
            local err_msg = format("HTTP %d", status)
            if (typeof(parsed) == "table" && "message" in parsed) {
                err_msg += ": " + parsed.message
            }
            throw err_msg
        }

        return parsed
    }

    // --- Auth ---

    async function login_password(email, password) {
        return await request("POST", "/auth/login", {
            login = email,
            password = password,
            undelete = false,
        }, 0, false)
    }

    async function submit_mfa_totp(ticket, code) {
        return await request("POST", "/auth/mfa/totp", {
            code = code,
            ticket = ticket,
        }, 0, false)
    }

    // --- Users & Guilds ---

    async function get_me() {
        return await request("GET", "/users/@me")
    }

    async function get_guilds() {
        return await request("GET", "/users/@me/guilds")
    }

    async function get_guild_channels(guild_id) {
        return await request("GET", "/guilds/" + guild_id + "/channels")
    }

    async function get_guild_roles(guild_id) {
        return await request("GET", "/guilds/" + guild_id + "/roles")
    }

    async function get_guild_member(guild_id, user_id) {
        return await request("GET", "/guilds/" + guild_id + "/members/" + user_id)
    }

    async function get_guild_members(guild_id, limit = 100) {
        return await request("GET", "/guilds/" + guild_id + "/members?limit=" + limit)
    }

    async function get_dm_channels() {
        return await request("GET", "/users/@me/channels")
    }

    async function create_dm(recipient_id) {
        return await request("POST", "/users/@me/channels", {
            recipient_id = recipient_id.tostring()
        })
    }

    async function get_relationships() {
        return await request("GET", "/users/@me/relationships")
    }

    // --- Messages ---

    async function get_messages(channel_id, limit = 50, before_id = null) {
        local q = "/channels/" + channel_id + "/messages?limit=" + limit
        if (before_id != null && before_id != "") {
            q += "&before=" + before_id
        }
        return await request("GET", q)
    }

    async function send_message(channel_id, content, reply_to_id = null) {
        local payload = { content = content }
        if (reply_to_id != null && reply_to_id != "") {
            payload["message_reference"] <- {
                message_id = reply_to_id.tostring(),
                fail_if_not_exists = false,
            }
        }
        return await request("POST", "/channels/" + channel_id + "/messages", payload)
    }

    async function send_message_with_files(channel_id, content, file_paths, reply_to_id = null) {
        if (token == "") throw "Not authenticated"
        local url = API_BASE + "/channels/" + channel_id + "/messages"
        local mp = Soup.Multipart.new("multipart/form-data")

        local payload = { content = content != null ? content : "" }
        if (reply_to_id != null && reply_to_id != "") {
            payload["message_reference"] <- {
                message_id = reply_to_id.tostring(),
                fail_if_not_exists = false,
            }
        }
        mp.append_form_string("payload_json", sqgi.json.stringify(payload))

        foreach (idx, fpath in file_paths) {
            local f = Gio.File.new_for_path(fpath)
            local res = f.load_contents(null)
            local raw_data = res[0]
            local basename = f.get_basename()
            local content_type = "application/octet-stream"
            try {
                local info = f.query_info("standard::content-type", Gio.FileQueryInfoFlags.none, null)
                if (info != null && info.get_content_type() != null) {
                    content_type = info.get_content_type()
                }
            } catch (e) {}
            local fbytes = GLib.Bytes.new(raw_data)
            mp.append_form_file("files[" + idx + "]", basename, content_type, fbytes)
        }

        local msg = Soup.Message.new_from_multipart(url, mp)
        local headers = msg.get_request_headers()
        headers.append("Authorization", _auth_header())
        headers.append("Accept", "application/json")

        local resp_bytes = await session.send_and_read_async(msg, GLib.PRIORITY_DEFAULT)
        local status = msg.get_status()
        local raw = resp_bytes != null ? resp_bytes.get_data() : ""
        if (status < 200 || status >= 300) {
            throw format("Upload failed (HTTP %d): %s", status, raw)
        }
        return sqgi.json.parse(raw)
    }

    async function edit_message(channel_id, message_id, content) {
        return await request("PATCH", "/channels/" + channel_id + "/messages/" + message_id, {
            content = content
        })
    }

    async function delete_message(channel_id, message_id) {
        return await request("DELETE", "/channels/" + channel_id + "/messages/" + message_id)
    }

    // --- Reactions ---

    function _encode_emoji(emoji_str) {
        return GLib.uri_escape_string(emoji_str, null, false)
    }

    async function get_reaction_users(channel_id, message_id, emoji_str, reaction, limit) {
        local path = "/channels/" + channel_id + "/messages/" + message_id +
            "/reactions/" + _encode_emoji(emoji_str) + "?limit=" + limit
        // Discord lists normal and super reactions separately on the same emoji.
        local counts = reaction.get("count_details", null)
        local users = []
        if (counts == null || counts.get("normal", 1) > 0)
            users = await request("GET", path + "&type=0")
        if (counts != null && counts.get("burst", 0) > 0 && users.len() < limit)
            users.extend(await request("GET", path + "&type=1"))
        return users
    }

    async function add_reaction(channel_id, message_id, emoji_str) {
        local enc = _encode_emoji(emoji_str)
        return await request("PUT", "/channels/" + channel_id + "/messages/" + message_id + "/reactions/" + enc + "/@me")
    }

    async function remove_reaction(channel_id, message_id, emoji_str) {
        local enc = _encode_emoji(emoji_str)
        return await request("DELETE", "/channels/" + channel_id + "/messages/" + message_id + "/reactions/" + enc + "/@me")
    }

    // --- Pins & Typing & Read Ack ---

    async function get_pins(channel_id) {
        return await request("GET", "/channels/" + channel_id + "/pins")
    }

    async function pin_message(channel_id, message_id) {
        return await request("PUT", "/channels/" + channel_id + "/pins/" + message_id)
    }

    async function unpin_message(channel_id, message_id) {
        return await request("DELETE", "/channels/" + channel_id + "/pins/" + message_id)
    }

    async function trigger_typing(channel_id) {
        return await request("POST", "/channels/" + channel_id + "/typing")
    }

    async function ack_message(channel_id, message_id) {
        if (auth_type == "bot") return null
        return await request("POST", "/channels/" + channel_id + "/messages/" + message_id + "/ack", {
            token = null
        })
    }

    // --- Guild & Channel Management ---

    async function edit_guild(guild_id, patch) {
        return await request("PATCH", "/guilds/" + guild_id, patch)
    }

    async function create_channel(guild_id, payload) {
        return await request("POST", "/guilds/" + guild_id + "/channels", payload)
    }

    async function edit_channel(channel_id, patch) {
        return await request("PATCH", "/channels/" + channel_id, patch)
    }

    async function delete_channel(channel_id) {
        return await request("DELETE", "/channels/" + channel_id)
    }

    // --- Search ---

    async function search_guild(guild_id, query) {
        local enc = GLib.uri_escape_string(query, null, false)
        return await request("GET", "/guilds/" + guild_id + "/messages/search?content=" + enc)
    }
}

return {
    DiscordRest = DiscordRest,
    API_BASE = API_BASE,
}
