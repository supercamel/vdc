// src/config.nut — Persistent configuration and XDG cache paths for VDC

local GLib = import("GLib")
local Gio  = import("Gio")

local CONFIG_DIR = GLib.get_user_config_dir() + "/pisschord"
local CACHE_DIR  = GLib.get_user_cache_dir() + "/pisschord"
local MEDIA_DIR  = CACHE_DIR + "/media"
local CONFIG_PATH = CONFIG_DIR + "/config.json"

function ensure_dirs() {
    GLib.mkdir_with_parents(CONFIG_DIR, 448) // 0700
    GLib.mkdir_with_parents(MEDIA_DIR, 448)
}

function default_config() {
    return {
        token = "",
        auth_type = "user", // "user" or "bot"
        save_token = true,
        theme = "catppuccin-frappe", // Gradience / Libadwaita theme id
        chat_background = {image="", tile=false, opacity=20, texture="none", texture_opacity=12},
        compact_mode = false,
        layout = "official",
        show_members = true,
        notifications = true,
        close_to_tray = false,
        draft_translation = {source="auto", target="en"},
        message_translation = {source="auto", target="en"},
        input_device = "",
        input_gain = 100,
        push_to_talk = false,
        ptt_key = "F8",
        last_guild_id = null,
        last_channel_id = null,
        last_channel_by_guild = {},
        window_width = 1280,
        window_height = 800,
    }
}

function load_config() {
    ensure_dirs()
    local cfg = default_config()
    local f = Gio.File.new_for_path(CONFIG_PATH)
    if (!f.query_exists(null)) {
        return cfg
    }
    try {
        local res = f.load_contents(null)
        local raw = res[0]
        if (typeof(raw) == "string" && raw.len() > 0) {
            local parsed = sqgi.json.parse(raw)
            if (typeof(parsed) == "table") {
                foreach (k, v in parsed) {
                    cfg[k] <- v
                }
            }
        }
    } catch (e) {
        print("[config] failed to load config: " + e + "\n")
    }
    return cfg
}

function save_config(cfg) {
    ensure_dirs()
    local to_save = {}
    foreach (k, v in cfg) {
        to_save[k] <- v
    }
    if (!("save_token" in cfg) || !cfg.save_token) {
        to_save.token <- ""
    }
    try {
        local text = sqgi.json.stringify(to_save)
        local f = Gio.File.new_for_path(CONFIG_PATH)
        f.replace_contents(
            text,
            null,
            false,
            Gio.FileCreateFlags.private | Gio.FileCreateFlags.replace_destination,
            null
        )
    } catch (e) {
        print("[config] failed to save config: " + e + "\n")
    }
}

return {
    CONFIG_DIR = CONFIG_DIR,
    CACHE_DIR = CACHE_DIR,
    MEDIA_DIR = MEDIA_DIR,
    CONFIG_PATH = CONFIG_PATH,
    ensure_dirs = ensure_dirs,
    default_config = default_config,
    load_config = load_config,
    save_config = save_config,
}
