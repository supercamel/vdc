// Discord may omit our member from READY or the first page of a large guild.
async function load_permissions(state, rest, gid) {
    if (gid == null || !(gid in state.guilds) || state.me == null) return
    if (state.get_guild_permissions(gid) == -1) return
    local guild = state.guilds[gid]
    local uid = state.me.id.tostring()
    local current = function() {
        return gid in state.guilds && state.guilds[gid] == guild &&
            state.me != null && state.me.id.tostring() == uid
    }
    if (state.my_role_ids(gid) == null) {
        local member = await rest.get_guild_member(gid, uid)
        if (!current()) return
        if (state.my_role_ids(gid) == null) {
            if (typeof(member) != "table" || !("roles" in member) || typeof(member.roles) != "array") {
                throw "Missing membership details"
            }
            if ("user" in member && member.user != null && member.user.id.tostring() != uid) {
                throw "Unexpected server member"
            }
            member["user"] <- state.me
            state.upsert_member(gid, member)
            state.bus.emit("members_updated", gid)
        }
    }
    if (state.missing_roles(gid)) {
        local roles = await rest.get_guild_roles(gid)
        if (!current()) return
        if (typeof(roles) != "array") throw "Missing server roles"
        if (state.missing_roles(gid)) state.upsert_guild({id = gid, roles = roles})
        state.bus.emit("members_updated", gid)
    }
    state.bus.emit("permissions_updated", gid)
}

async function save(state, rest, gid, patch) {
    if (!state.can_manage_guild(gid)) throw "You no longer have permission to edit this server."
    local guild = state.guilds[gid]
    local updated = await rest.edit_guild(gid, patch)
    if (!(gid in state.guilds) || state.guilds[gid] != guild) throw "This server is no longer available."
    if (typeof(updated) != "table" || !("id" in updated) || updated.id.tostring() != gid) {
        throw "Discord did not return the updated server."
    }
    state.upsert_guild(updated)
    state.bus.emit("guilds_updated", gid)
}

// A category move is a normal channel edit. Only sync overwrites on explicit request.
async function save_channel(state, rest, gid, cid, fields, sync = false) {
    if (!(gid in state.guilds)) throw "This server is no longer available."
    local guild = state.guilds[gid]
    local creating = cid == null
    local ch = fields
    if (!creating) {
        if (!state.can_edit_channel(cid) || state.channels[cid].guild_id.tostring() != gid) {
            throw "You no longer have permission to edit this channel."
        }
        ch = state.channels[cid]
    }
    local parent_id = ("parent_id" in fields) ? fields.parent_id : null
    if (creating || "parent_id" in fields) {
        if ("parent_id" in fields && !state.can_categorize(ch)) throw "This channel cannot be placed in a category."
        if (!state.can_place_channel(gid, parent_id)) throw "This destination is no longer available to you."
    }
    local payload = clone fields
    if (sync) {
        if (creating || !state.can_sync_category(ch, parent_id)) throw "Cannot sync this category’s permissions."
        payload["permission_overwrites"] <- state.channels[parent_id].permission_overwrites
    }
    local result = null
    if (creating) result = await rest.create_channel(gid, payload)
    else result = await rest.edit_channel(cid, payload)
    if (!(gid in state.guilds) || state.guilds[gid] != guild) throw "This server is no longer available."
    if (typeof(result) != "table" || !("id" in result) || (!creating && result.id.tostring() != cid)) {
        throw "Discord did not return the saved channel."
    }
    result["guild_id"] <- gid
    state.upsert_channel(result)
    local saved = state.channels[result.id.tostring()]
    if (parent_id != null) state.bus.emit("channel_placed", parent_id)
    state.bus.emit("channels_updated", saved)
    return saved
}

return { load_permissions = load_permissions, save = save, save_channel = save_channel }
