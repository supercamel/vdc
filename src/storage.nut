// src/storage.nut — Persistent SQLite Local Storage via sqsql (Ooblerg package)

local GLib = import("GLib")
local sql  = import("sqsql.nut")

local DATA_DIR = GLib.get_user_data_dir() + "/pisschord"
local DB_PATH  = DATA_DIR + "/pisschord.db"

class LocalStorage {
    db = null
    db_path = null
    sqlite_version = ""

    constructor(custom_path = null) {
        GLib.mkdir_with_parents(DATA_DIR, 448) // 0700
        db_path = (custom_path != null) ? custom_path : DB_PATH
        db = sql.connect({
            driver = "sqlite",
            database = db_path,
            timeout = 10,
        })
        sqlite_version = db.scalar("SELECT sqlite_version()")
        _init_schema()
    }

    function close() {
        if (db != null) {
            try { db.close() } catch (e) {}
            db = null
        }
    }

    function _init_schema() {
        db.execute("PRAGMA journal_mode = WAL")
        db.execute("PRAGMA synchronous = NORMAL")

        db.execute(
            "CREATE TABLE IF NOT EXISTS settings (" +
            "  key TEXT PRIMARY KEY," +
            "  value TEXT NOT NULL" +
            ")"
        )
        db.execute(
            "CREATE TABLE IF NOT EXISTS guilds (" +
            "  id TEXT PRIMARY KEY," +
            "  name TEXT," +
            "  icon TEXT," +
            "  ord INTEGER DEFAULT 0," +
            "  json TEXT NOT NULL," +
            "  updated_at INTEGER NOT NULL" +
            ")"
        )
        db.execute(
            "CREATE TABLE IF NOT EXISTS channels (" +
            "  id TEXT PRIMARY KEY," +
            "  guild_id TEXT," +
            "  type INTEGER DEFAULT 0," +
            "  name TEXT," +
            "  last_message_id TEXT," +
            "  json TEXT NOT NULL," +
            "  updated_at INTEGER NOT NULL" +
            ")"
        )
        db.execute(
            "CREATE TABLE IF NOT EXISTS users (" +
            "  id TEXT PRIMARY KEY," +
            "  username TEXT," +
            "  global_name TEXT," +
            "  avatar TEXT," +
            "  json TEXT NOT NULL," +
            "  updated_at INTEGER NOT NULL" +
            ")"
        )
        db.execute(
            "CREATE TABLE IF NOT EXISTS messages (" +
            "  id TEXT PRIMARY KEY," +
            "  channel_id TEXT NOT NULL," +
            "  guild_id TEXT," +
            "  author_id TEXT," +
            "  content TEXT," +
            "  timestamp TEXT," +
            "  pinned INTEGER DEFAULT 0," +
            "  json TEXT NOT NULL" +
            ")"
        )
        db.execute("CREATE INDEX IF NOT EXISTS idx_messages_channel_id ON messages(channel_id, id)")
        db.execute("CREATE INDEX IF NOT EXISTS idx_messages_history ON messages(channel_id, length(id) DESC, id DESC)")
        db.execute("CREATE INDEX IF NOT EXISTS idx_messages_guild_id ON messages(guild_id)")

        db.execute(
            "CREATE TABLE IF NOT EXISTS read_states (" +
            "  channel_id TEXT PRIMARY KEY," +
            "  last_message_id TEXT," +
            "  mention_count INTEGER DEFAULT 0," +
            "  unread INTEGER DEFAULT 0" +
            ")"
        )
        db.execute(
            "CREATE TABLE IF NOT EXISTS drafts (" +
            "  channel_id TEXT PRIMARY KEY," +
            "  content TEXT NOT NULL," +
            "  updated_at INTEGER NOT NULL" +
            ")"
        )
    }

    function _now_sec() {
        return GLib.get_real_time() / 1000000
    }

    // --- Settings ---

    function load_settings(defaults) {
        local cfg = {}
        foreach (k, v in defaults) cfg[k] <- v
        try {
            local rows = db.query("SELECT key, value FROM settings")
            foreach (r in rows) {
                try {
                    cfg[r.key] <- sqgi.json.parse(r.value)
                } catch (e) {
                    cfg[r.key] <- r.value
                }
            }
        } catch (e) {
            print("[storage] load_settings error: " + e + "\n")
        }
        return cfg
    }

    function save_settings(cfg) {
        local save_tok = ("save_token" in cfg) && cfg.save_token
        try {
            db.transaction(function(tx) {
                foreach (k, v in cfg) {
                    local val = (k == "token" && !save_tok) ? "" : v
                    tx.execute(
                        "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                        [k.tostring(), sqgi.json.stringify(val)]
                    )
                }
            })
        } catch (e) {
            print("[storage] save_settings error: " + e + "\n")
        }
    }

    // --- Users ---

    function save_user(u) {
        if (u == null || !("id" in u)) return
        try {
            db.execute(
                "INSERT OR REPLACE INTO users(id, username, global_name, avatar, json, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                [
                    u.id.tostring(),
                    ("username" in u && u.username != null) ? u.username : "",
                    ("global_name" in u && u.global_name != null) ? u.global_name : "",
                    ("avatar" in u && u.avatar != null) ? u.avatar : "",
                    sqgi.json.stringify(u),
                    _now_sec()
                ]
            )
        } catch (e) {}
    }

    // --- Guilds & Channels ---

    function save_guild(g, ord = 0) {
        if (g == null || !("id" in g)) return
        try {
            local slim = {
                id = g.id.tostring(),
                name = ("name" in g && g.name != null) ? g.name : "Server",
                icon = ("icon" in g) ? g.icon : null,
            }
            db.execute(
                "INSERT OR REPLACE INTO guilds(id, name, icon, ord, json, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                [slim.id, slim.name, slim.icon != null ? slim.icon : "", ord, sqgi.json.stringify(slim), _now_sec()]
            )
        } catch (e) {}
    }

    function save_channel(ch) {
        if (ch == null || !("id" in ch)) return
        try {
            db.execute(
                "INSERT OR REPLACE INTO channels(id, guild_id, type, name, last_message_id, json, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                [
                    ch.id.tostring(),
                    ("guild_id" in ch && ch.guild_id != null) ? ch.guild_id.tostring() : null,
                    ("type" in ch && ch.type != null) ? ch.type : 0,
                    ("name" in ch && ch.name != null) ? ch.name : "",
                    ("last_message_id" in ch && ch.last_message_id != null) ? ch.last_message_id.tostring() : null,
                    sqgi.json.stringify(ch),
                    _now_sec()
                ]
            )
        } catch (e) {}
    }

    // --- Messages ---

    function save_message(msg) {
        if (msg == null || !("id" in msg) || !("channel_id" in msg)) return
        try {
            local aid = ("author" in msg && msg.author != null && "id" in msg.author) ? msg.author.id.tostring() : null
            local gid = ("guild_id" in msg && msg.guild_id != null) ? msg.guild_id.tostring() : null
            local content = ("content" in msg && msg.content != null) ? msg.content : ""
            local ts = ("timestamp" in msg && msg.timestamp != null) ? msg.timestamp : ""
            local pinned = ("pinned" in msg && msg.pinned == true) ? 1 : 0
            db.execute(
                "INSERT OR REPLACE INTO messages(id, channel_id, guild_id, author_id, content, timestamp, pinned, json) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                [msg.id.tostring(), msg.channel_id.tostring(), gid, aid, content, ts, pinned, sqgi.json.stringify(msg)]
            )
        } catch (e) {}
    }

    function save_messages_batch(msg_list) {
        if (msg_list == null || msg_list.len() == 0) return
        try {
            db.transaction(function(tx) {
                foreach (msg in msg_list) {
                    if (msg == null || !("id" in msg) || !("channel_id" in msg)) continue
                    local aid = ("author" in msg && msg.author != null && "id" in msg.author) ? msg.author.id.tostring() : null
                    local gid = ("guild_id" in msg && msg.guild_id != null) ? msg.guild_id.tostring() : null
                    local content = ("content" in msg && msg.content != null) ? msg.content : ""
                    local ts = ("timestamp" in msg && msg.timestamp != null) ? msg.timestamp : ""
                    local pinned = ("pinned" in msg && msg.pinned == true) ? 1 : 0
                    tx.execute(
                        "INSERT OR REPLACE INTO messages(id, channel_id, guild_id, author_id, content, timestamp, pinned, json) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                        [msg.id.tostring(), msg.channel_id.tostring(), gid, aid, content, ts, pinned, sqgi.json.stringify(msg)]
                    )
                }
            })
        } catch (e) {
            print("[storage] save_messages_batch error: " + e + "\n")
        }
    }

    function delete_message(message_id) {
        if (message_id == null) return
        try {
            db.execute("DELETE FROM messages WHERE id = ?", [message_id.tostring()])
        } catch (e) {}
    }

    function load_channel_messages(channel_id, limit = 50) {
        local out = []
        if (channel_id == null) return out
        try {
            // Fetch newest N rows, then reverse to oldest -> newest
            local rows = db.query(
                "SELECT json FROM messages WHERE channel_id = ? ORDER BY length(id) DESC, id DESC LIMIT ?",
                [channel_id.tostring(), limit]
            )
            for (local i = rows.len() - 1; i >= 0; i--) {
                try {
                    out.append(sqgi.json.parse(rows[i].json))
                } catch (e) {}
            }
        } catch (e) {
            print("[storage] load_channel_messages error: " + e + "\n")
        }
        return out
    }

    function search_messages(query_text, guild_id = null, channel_id = null, limit = 50) {
        local out = []
        if (query_text == null || query_text.len() == 0) return out
        local pattern = "%" + query_text + "%"
        try {
            local rows = null
            if (guild_id != null) {
                rows = db.query(
                    "SELECT json FROM messages WHERE guild_id = ? AND content LIKE ? ORDER BY length(id) DESC, id DESC LIMIT ?",
                    [guild_id.tostring(), pattern, limit]
                )
            } else if (channel_id != null) {
                rows = db.query(
                    "SELECT json FROM messages WHERE channel_id = ? AND content LIKE ? ORDER BY length(id) DESC, id DESC LIMIT ?",
                    [channel_id.tostring(), pattern, limit]
                )
            } else {
                rows = db.query(
                    "SELECT json FROM messages WHERE content LIKE ? ORDER BY length(id) DESC, id DESC LIMIT ?",
                    [pattern, limit]
                )
            }
            foreach (r in rows) {
                try { out.append(sqgi.json.parse(r.json)) } catch (e) {}
            }
        } catch (e) {
            print("[storage] search_messages error: " + e + "\n")
        }
        return out
    }

    // --- Read States ---

    function save_read_state(channel_id, rs) {
        if (channel_id == null || rs == null) return
        try {
            db.execute(
                "INSERT OR REPLACE INTO read_states(channel_id, last_message_id, mention_count, unread) VALUES (?, ?, ?, ?)",
                [
                    channel_id.tostring(),
                    ("last_message_id" in rs && rs.last_message_id != null) ? rs.last_message_id.tostring() : null,
                    ("mention_count" in rs && rs.mention_count != null) ? rs.mention_count : 0,
                    ("unread" in rs && rs.unread) ? 1 : 0
                ]
            )
        } catch (e) {}
    }

    function load_read_states() {
        local map = {}
        try {
            local rows = db.query("SELECT channel_id, last_message_id, mention_count, unread FROM read_states")
            foreach (r in rows) {
                map[r.channel_id] <- {
                    last_message_id = r.last_message_id,
                    mention_count = r.mention_count != null ? r.mention_count : 0,
                    unread = (r.unread != null && r.unread != 0),
                }
            }
        } catch (e) {}
        return map
    }

    // --- Per-channel Composer Drafts ---

    function get_draft(channel_id) {
        if (channel_id == null) return ""
        try {
            local row = db.one("SELECT content FROM drafts WHERE channel_id = ?", [channel_id.tostring()])
            if (row != null && "content" in row && row.content != null) return row.content
        } catch (e) {}
        return ""
    }

    function save_draft(channel_id, content) {
        if (channel_id == null) return
        try {
            if (content == null || content.len() == 0) {
                db.execute("DELETE FROM drafts WHERE channel_id = ?", [channel_id.tostring()])
            } else {
                db.execute(
                    "INSERT OR REPLACE INTO drafts(channel_id, content, updated_at) VALUES (?, ?, ?)",
                    [channel_id.tostring(), content, _now_sec()]
                )
            }
        } catch (e) {}
    }

    // --- Maintenance & Stats ---

    function get_stats() {
        try {
            return {
                path = db_path,
                sqlite_version = sqlite_version,
                messages = db.scalar("SELECT count(*) FROM messages"),
                users = db.scalar("SELECT count(*) FROM users"),
                channels = db.scalar("SELECT count(*) FROM channels"),
                guilds = db.scalar("SELECT count(*) FROM guilds"),
                drafts = db.scalar("SELECT count(*) FROM drafts"),
            }
        } catch (e) {
            return { path = db_path, sqlite_version = sqlite_version, messages = 0, users = 0, channels = 0, guilds = 0, drafts = 0 }
        }
    }

    function clear_cache() {
        try {
            db.transaction(function(tx) {
                tx.execute("DELETE FROM messages")
                tx.execute("DELETE FROM users")
                tx.execute("DELETE FROM channels")
                tx.execute("DELETE FROM guilds")
                tx.execute("DELETE FROM read_states")
            })
            db.execute("VACUUM")
        } catch (e) {
            print("[storage] clear_cache error: " + e + "\n")
        }
    }
}

return {
    LocalStorage = LocalStorage,
    DATA_DIR = DATA_DIR,
    DB_PATH = DB_PATH,
}
