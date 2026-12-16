// src/media.nut — Async CDN Media Loader with Memory + Disk Cache

local GLib = import("GLib")
local Gio  = import("Gio")
local Gdk  = import("Gdk", "4.0")
local Soup = import("Soup", "3.0")
local Config = import("config.nut")

local CDN_BASE = "https://cdn.discordapp.com"
local MAX_TEXTURES = 512
local TEXTURE_BUDGET = 32 * 1024 * 1024

// Estimate a decoded 8-bit RGBA frame, independent of compressed file size.
function texture_cost(tex) {
    return tex.get_width() * tex.get_height() * 4
}

class MediaCache {
    session = null
    textures = null    // url -> Gdk.Texture
    texture_order = null  // least recently used first
    texture_bytes = 0
    in_flight = null   // url -> array of callbacks
    file_in_flight = null // url -> array of callbacks

    constructor() {
        session = Soup.Session.new()
        textures = {}
        texture_order = []
        in_flight = {}
        file_in_flight = {}
        Config.ensure_dirs()
    }

    function avatar_url(user, size = 64) {
        if (user == null || !("id" in user)) return null
        if ("avatar" in user && user.avatar != null && user.avatar != "") {
            local ext = (user.avatar.find("a_") == 0) ? "png" : "png"
            return format("%s/avatars/%s/%s.%s?size=%d", CDN_BASE, user.id.tostring(), user.avatar, ext, size)
        }
        return null
    }

    function emoji_url(id, animated = false) {
        return CDN_BASE + "/emojis/" + id + (animated ? ".gif?size=64" : ".png?size=32")
    }

    function guild_icon_url(guild, size = 64) {
        if (guild == null || !("id" in guild)) return null
        if ("icon" in guild && guild.icon != null && guild.icon != "") {
            return format("%s/icons/%s/%s.png?size=%d", CDN_BASE, guild.id.tostring(), guild.icon, size)
        }
        return null
    }

    function _cache_path(url, ext = "img") {
        local hash = GLib.compute_checksum_for_string(GLib.ChecksumType.sha256, url, -1)
        return Config.MEDIA_DIR + "/" + hash + "." + ext
    }

    // Download any media file (audio/video) to local disk cache and invoke callback(local_path_or_null, err_or_null)
    function download_file(url, ext, callback) {
        if (url == null || url == "") {
            callback(null, "Empty URL")
            return
        }
        local safe_ext = (ext != null && ext != "") ? ext : "bin"
        local path = _cache_path(url, safe_ext)
        local disk_file = Gio.File.new_for_path(path)
        if (disk_file.query_exists(null)) {
            callback(path, null)
            return
        }
        if (url in file_in_flight) {
            file_in_flight[url].append(callback)
            return
        }

        file_in_flight[url] <- [callback]
        local self = this

        local task = async function() {
            local msg = Soup.Message.new("GET", url)
            local bytes = await self.session.send_and_read_async(msg, GLib.PRIORITY_DEFAULT)
            local status = msg.get_status()
            if (status < 200 || status >= 300 || bytes == null) {
                throw "HTTP " + status
            }
            local data = bytes.get_data()
            local f = Gio.File.new_for_path(path)
            await f.replace_contents_async(data, null, false, Gio.FileCreateFlags.replace_destination, null)

            local cbs = self.file_in_flight[url]
            delete self.file_in_flight[url]
            foreach (cb in cbs) {
                try { cb(path, null) } catch (e) {}
            }
        }

        task().catch(function(e) {
            if (url in self.file_in_flight) {
                local cbs = self.file_in_flight[url]
                delete self.file_in_flight[url]
                foreach (cb in cbs) {
                    try { cb(null, e.tostring()) } catch (err) {}
                }
            }
        })
    }

    // Keep the original format, resolution, animation and metadata. A texture
    // holds one decoded frame and cannot reproduce the original file.
    async function save_image(url, destination) {
        local raw = null
        try {
            local source = Gio.File.new_for_path(_cache_path(url))
            local result = await source.load_contents_async(null)
            raw = result[0]
        } catch (e) {}
        if (raw == null || raw.len() == 0) {
            local msg = Soup.Message.new("GET", url)
            local bytes = await session.send_and_read_async(msg, GLib.PRIORITY_DEFAULT)
            if (msg.get_status() < 200 || msg.get_status() >= 300 || bytes == null)
                throw "Could not download image"
            Gdk.Texture.new_from_bytes(bytes)
            raw = bytes.get_data()
        }
        await destination.replace_contents_async(raw, null, false, Gio.FileCreateFlags.replace_destination, null)
    }

    // A widget can keep displaying an evicted texture. The original file
    // stays on disk for the viewer, Save As, and subsequent requests.
    function _remember_texture(url, tex) {
        local bytes = texture_cost(tex)
        if (bytes > TEXTURE_BUDGET) return
        while (texture_order.len() >= MAX_TEXTURES || texture_bytes + bytes > TEXTURE_BUDGET) {
            local oldest = texture_order.remove(0)
            texture_bytes -= texture_cost(textures[oldest])
            delete textures[oldest]
        }
        textures[url] <- tex
        texture_order.append(url)
        texture_bytes += bytes
    }

    function load_texture(url, callback) {
        if (url == null || url == "") {
            callback(null)
            return
        }
        if (url in textures) {
            local index = texture_order.find(url)
            if (index != null) texture_order.append(texture_order.remove(index))
            callback(textures[url])
            return
        }
        if (url in in_flight) {
            in_flight[url].append(callback)
            return
        }

        // Load from disk cache or network asynchronously so we never block the GTK main thread
        in_flight[url] <- [callback]
        local path = _cache_path(url)
        local self = this

        local task = async function() {
            local tex = null
            local disk_file = Gio.File.new_for_path(path)
            try {
                local res = await disk_file.load_contents_async(null)
                local raw = (typeof(res) == "array" && res.len() > 0) ? res[0] : null
                if (typeof(raw) == "string" && raw.len() > 0) {
                    tex = Gdk.Texture.new_from_bytes(GLib.Bytes.new(raw))
                }
            } catch (e) {}

            if (tex == null) {
                local msg = Soup.Message.new("GET", url)
                local bytes = await self.session.send_and_read_async(msg, GLib.PRIORITY_DEFAULT)
                local status = msg.get_status()
                if (status < 200 || status >= 300 || bytes == null) {
                    throw "HTTP " + status
                }
                tex = Gdk.Texture.new_from_bytes(bytes)
                // Persist to disk cache asynchronously (fire-and-forget, never blocks UI)
                try {
                    local f = Gio.File.new_for_path(path)
                    f.replace_contents_bytes_async(
                        bytes,
                        null,
                        false,
                        Gio.FileCreateFlags.replace_destination,
                        null,
                        function(src, res) {
                            try { f.replace_contents_finish(res) } catch (e) {}
                        }
                    )
                } catch (e) {}
            }

            self._remember_texture(url, tex)
            local cbs = self.in_flight[url]
            delete self.in_flight[url]
            foreach (cb in cbs) {
                try { cb(tex) } catch (e) {}
            }
        }

        task().catch(function(e) {
            if (url in self.in_flight) {
                local cbs = self.in_flight[url]
                delete self.in_flight[url]
                foreach (cb in cbs) {
                    try { cb(null) } catch (err) {}
                }
            }
        })
    }

    function monogram(text) {
        if (text == null || text == "") return "?"
        local parts = split(text, " -_")
        if (parts.len() >= 2 && parts[0].len() > 0 && parts[1].len() > 0) {
            return (GLib.utf8_substring(parts[0], 0, 1) + GLib.utf8_substring(parts[1], 0, 1)).toupper()
        }
        return GLib.utf8_substring(text, 0, GLib.utf8_strlen(text, -1) >= 2 ? 2 : 1).toupper()
    }

    function color_index_for_id(id_str) {
        if (id_str == null || id_str == "") return 0
        local h = 0
        for (local i = 0; i < id_str.len(); i++) {
            h = (h * 31 + id_str[i]) & 0x7fffffff
        }
        return h % 10
    }

    function color_for_id(id_str) {
        local palette = [
            "#5865f2", "#3ba55c", "#faa61a", "#ed4245",
            "#eb459e", "#9b59b6", "#1abc9c", "#e67e22",
            "#3498db", "#e91e63"
        ]
        return palette[color_index_for_id(id_str)]
    }
}

return {
    MediaCache = MediaCache,
    CDN_BASE = CDN_BASE,
}
