// Commands from the server rail always carry their own target, independent of selection.
local Settings = import("server_settings.nut")
local Members = import("member_actions.nut")
local Admin = import("guild_admin.nut")

function mark_read(state, gid) {
    local reads = []
    local channels = gid == null ? state.dm_channels : state.guild_channels.get(gid, [])
    foreach (cid in channels) {
        if (!state.is_channel_unread(cid)) continue
        state.mark_channel_read(cid)
        local mid = state.read_states[cid].last_message_id
        if (mid != null) reads.append({channel_id=cid, message_id=mid.tostring()})
    }
    state.bus.emit("channels_updated", null)
    state.bus.emit("guilds_updated", null)
    return reads
}

// Keep folder metadata, other guilds and their relative order intact.
function move(folders, gid, destination) {
    local result = [], target = null
    foreach (folder in folders) {
        local f = clone folder
        f.guild_ids = clone folder.guild_ids
        local index = f.guild_ids.find(gid)
        if (index != null) f.guild_ids.remove(index)
        if (f.get("id", null) != null && f.id.tostring() == destination) target = f
        if (f.guild_ids.len() || target == f) result.append(f)
    }
    if (target != null) target.guild_ids.append(gid)
    else if (destination == "top" || destination == "bottom") {
        local single = {id=null, name=null, color=null, guild_ids=[gid]}
        result.insert(destination == "top" ? 0 : result.len(), single)
    } else throw "That folder no longer exists."
    return result
}

async function run(state, rest, gid, op, value = null) {
    if (state.mode != "connected" || state.me == null || !(gid in state.guilds))
        throw "Reconnect to this server first."
    local guild = state.guilds[gid], uid = state.me.id.tostring()
    local current = function() {
        if (state.me == null || state.me.id.tostring() != uid || state.guilds.get(gid, null) != guild)
            throw "The account or server has changed."
    }
    if (op == "delete") {
        if (!state.owns_guild(gid)) throw "Only the server owner can delete this server."
        if (value == null || value.get("guild", null) != guild || guild.get("name", "") == "" ||
            value.get("name", null) != guild.name)
            throw "The server or its name has changed. Reopen Server Settings to confirm."
        await rest.request("DELETE", "/guilds/" + gid)
        if (state.guilds.get(gid, null) == guild) state.remove_guild(gid)
        return
    }
    if (op == "leave") {
        if (state.owns_guild(gid)) throw "Transfer ownership before leaving this server."
        await rest.request("DELETE", "/users/@me/guilds/" + gid)
        if (state.guilds.get(gid, null) == guild) state.remove_guild(gid)
        return
    }
    if (op == "invite") {
        await Admin.load_permissions(state, rest, gid)
        current()
        local cid = Members.invite_channel(state, gid, null)
        if (cid == null) throw "You need Create Invite permission in a visible channel."
        local invite = await rest.request("POST", "/channels/" + cid + "/invites", {unique=true,max_age=86400,max_uses=1})
        current()
        if (invite == null || !invite.get("code", null)) throw "Discord did not return an invite."
        return "https://discord.gg/" + invite.code
    }
    if (state.config.get("auth_type", "user") == "bot") throw "This setting requires a user account."
    if (op == "settings") {
        local saved = await rest.request("PATCH", "/users/@me/guilds/" + gid + "/settings", value)
        current()
        local patch = clone value
        if (typeof(saved) == "table") foreach (key, v in saved) patch[key] <- v
        patch.guild_id <- gid
        Settings.merge(state, patch)
    } else if (op == "profile") {
        await Admin.load_permissions(state, rest, gid)
        current()
        if (value == null) {
            local data = await rest.request("GET", "/users/" + uid + "/profile?guild_id=" + gid)
            current()
            local profile = data.get("guild_member_profile", null)
            local member = data.get("guild_member", null)
            if (member == null) member = state.members.get(gid, {}).get(uid, {})
            return {nick=member.get("nick", null), can_nick=Members.permissions(state, gid, uid).nick,
                pronouns=profile == null ? null : profile.get("pronouns", null),
                bio=profile == null ? null : profile.get("bio", null)}
        }
        if ("nick" in value && !Members.permissions(state, gid, uid).nick)
            throw "You don't have permission to change your nickname."
        if (value.len() == 0) return
        await rest.request("PATCH", "/guilds/" + gid + "/members/@me", value)
        current()
        if ("nick" in value) {
            state.upsert_member(gid, {user=state.me, nick=value.nick})
            state.bus.emit("members_updated", gid)
            state.bus.emit("member_display_changed", gid)
        }
    } else if (op == "privacy" || op == "move") {
        // Read again at submission so changing one server preserves other settings.
        local path = "/users/@me/settings"
        local prefs = await rest.request("GET", path)
        current()
        if (op == "privacy") {
            if (typeof(prefs.get("restricted_guilds", null)) != "array") throw "Direct message settings are unavailable."
            local ids = clone prefs.restricted_guilds
            local index = ids.find(gid)
            if (value == null) return index == null
            if (value == (index == null)) return
            if (value) ids.remove(index)
            else ids.append(gid)
            await rest.request("PATCH", path, {restricted_guilds=ids})
        } else {
            local folders = prefs.get("guild_folders", null)
            if (typeof(folders) != "array" || !folders.len()) throw "Server order is unavailable."
            if (value == null) return folders
            local updated = move(folders, gid, value)
            await rest.request("PATCH", path, {guild_folders=updated})
            current()
            local order = []
            foreach (folder in updated) order.extend(folder.guild_ids)
            state.apply_guild_order(order)
            state.bus.emit("guilds_updated", gid)
        }
    } else throw "Unknown server action."
}

return {run=run, mark_read=mark_read, move=move}
