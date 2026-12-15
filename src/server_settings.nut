// Per-server gateway preferences. Keep channel overrides indexed for the sidebar.
local GLib = import("GLib")
local ALL = 8192, OPT_IN = 16384, INCLUDED = 4096
local levels = ["All Messages", "Only @mentions", "Nothing"]

function merge(state, data, notify = true) {
    if (typeof(data) != "table" || data.get("guild_id", null) == null) return
    local gid = data.guild_id.tostring()
    local settings = state.guild_settings.get(gid, {})
    foreach (key, value in data) {
        if (key == "channel_overrides") {
            local indexed = {}
            if (typeof(value) == "array") {
                foreach (item in value) {
                    if (item.get("channel_id", null) != null) indexed[item.channel_id.tostring()] <- item
                }
            }
            settings.channel_overrides <- indexed
        } else settings[key] <- value
    }
    state.guild_settings[gid] <- settings
    if (notify) {
        state.bus.emit("channels_updated", {guild_id=gid})
        state.bus.emit("guilds_updated", gid)
    }
}

function muted(s) {
    if (s == null || !s.get("muted", false)) return false
    local config = s.get("mute_config", null)
    if (config == null || !config.get("end_time", null)) return true
    local until = GLib.DateTime.new_from_iso8601(config.end_time, null)
    return until == null || until.to_unix() > GLib.get_real_time() / 1000000
}

function mute_patch(seconds) {
    local patch = {muted=seconds != 0, mute_config=null}
    if (seconds > 0) patch.mute_config = {
        selected_time_window=seconds,
        end_time=GLib.DateTime.new_now_utc().add_seconds(seconds).format_iso8601()
    }
    return patch
}

function show_all(s) { return (s.get("flags", 0) & OPT_IN) == 0 }
function toggle_all(s) {
    return {flags=(s.get("flags", 0) & ~(ALL | OPT_IN)) | (show_all(s) ? OPT_IN : ALL)}
}

function overrides(s, ch) {
    local ids = s.get("channel_overrides", {})
    local parent = ch.get("parent_id", null)
    return [ids.get(ch.id.tostring(), {}), parent != null ? ids.get(parent.tostring(), {}) : {}]
}

function visible(state, gid, ch) {
    if (!(gid in state.guild_settings)) return true
    local s = state.guild_settings[gid]
    if (show_all(s) && !s.get("hide_muted_channels", false)) return true
    local o = overrides(s, ch)
    if (s.get("hide_muted_channels", false) && (muted(o[0]) || muted(o[1]))) return false
    return show_all(s) || ((o[0].get("flags", 0) | o[1].get("flags", 0)) & INCLUDED) != 0
}

function level(state, gid) {
    local value = state.guild_settings.get(gid, {}).get("message_notifications", 3)
    if (value == 3) value = state.guilds.get(gid, {}).get("default_message_notifications", 1)
    return value == 0 || value == 2 ? value : 1
}

function should_notify(state, gid, cid, mentioned) {
    if (gid == null) return mentioned
    local s = state.guild_settings.get(gid, {})
    if (muted(s)) return false
    local mode = level(state, gid)
    if (cid in state.channels) {
        local o = overrides(s, state.channels[cid])
        if (muted(o[0]) || muted(o[1])) return false
        foreach (item in o) {
            local setting = item.get("message_notifications", 3)
            if (setting != 3) { mode = setting; break }
        }
    }
    return mode == 0 || (mode == 1 && mentioned)
}

return {merge=merge, overrides=overrides, muted=muted, mute_patch=mute_patch, visible=visible,
    show_all=show_all, toggle_all=toggle_all, levels=levels, level=level, should_notify=should_notify}
