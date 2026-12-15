// Member actions use the current gateway snapshot both when opening a menu
// and when submitting a selection. Discord makes the final permission check.
local GLib = import("GLib")

function member(state, gid, uid) {
    return gid in state.members ? state.members[gid].get(uid, null) : null
}

function higher(a, b) {
    if (a.position != b.position) return a.position > b.position
    local x = a.id.tostring(), y = b.id.tostring()
    return x.len() != y.len() ? x.len() < y.len() : x < y
}

function top_role(state, gid, ids) {
    if (typeof(ids) != "array" || !(gid in state.roles)) return null
    local best = {id=gid, position=0}
    foreach (id in ids) {
        local role = state.roles[gid].get(id.tostring(), null)
        if (role == null || role.get("position", null) == null) return null
        if (higher(role, best)) best = role
    }
    return best
}

function permissions(state, gid, uid) {
    local result = {nick=false, kick=false, ban=false, timeout=false, roles=false, owner=false, top=null}
    local target = member(state, gid, uid)
    if (state.me == null || !(gid in state.guilds)) return result
    local mine = state.me.id.tostring()
    local bits = state.get_guild_permissions(gid)
    local has = @(flag) (bits & (flag | 8)) != 0
    if (uid == mine) {
        result.nick = has(67108864)
        return result
    }
    if (target == null) return result
    local owner = state.guilds[gid].get("owner_id", null)
    result.owner = bits == -1
    if (!result.owner && (owner == null || owner.tostring() == uid)) return result
    result.top = top_role(state, gid, state.my_role_ids(gid))
    local theirs = top_role(state, gid, target.get("roles", null))
    if (!result.owner && (result.top == null || theirs == null || !higher(result.top, theirs))) return result
    result.nick = has(134217728)
    result.kick = has(2)
    result.ban = has(4)
    result.roles = has(268435456) && typeof(target.get("roles", null)) == "array"
    result.timeout = has(1099511627776) && theirs != null
    if (result.timeout) {
        foreach (rid in target.roles) {
            local role = state.roles[gid][rid.tostring()]
            if ((state._parse_perm_bits(role.get("permissions", null)) & 8) != 0) result.timeout = false
        }
    }
    return result
}

function editable_role(p, gid, role) {
    return p.roles && role.id.tostring() != gid && !role.get("managed", false) &&
        (p.owner || (role.get("position", null) != null && higher(p.top, role)))
}

function invite_channel(state, gid, uid) {
    if (!(gid in state.guild_channels) || (uid != null && member(state, gid, uid) != null)) return null
    foreach (cid in state.guild_channels[gid]) {
        if (!(cid in state.channels)) continue
        local ch = state.channels[cid]
        if ([0, 5, 2].find(ch.get("type", 0)) == null) continue
        if ((state._channel_permissions(gid, ch) & 1025) == 1025) return cid
    }
    return null
}

async function direct_channel(state, rest, uid) {
    foreach (cid in state.dm_channels) {
        local ch = state.channels.get(cid, null)
        if (ch == null || ch.get("type", null) != 1) continue
        local people = ch.get("recipients", null)
        if (typeof(people) == "array" && people.len() == 1 && people[0].id.tostring() == uid) return cid
        if (typeof(ch.get("recipient_ids", null)) == "array" && ch.recipient_ids.find(uid) != null) return cid
    }
    local account = state.me.id
    local ch = await rest.create_dm(uid)
    if (state.me == null || account != state.me.id || ch == null || ch.get("type", null) != 1)
        throw "Direct message unavailable."
    state.upsert_channel(ch)
    return ch.id.tostring()
}

async function relationship(state, rest, uid, op) {
    if (state.me == null || state.me.id.tostring() == uid || state.config.get("auth_type", "user") == "bot")
        throw "This account cannot change that relationship."
    local current = state.relationships.get(uid, {})
    local kind = current.get("type", 0)
    local path = "/users/@me/relationships/" + uid
    local account = state.me.id
    local patch = {id=uid}
    if (op == "ignore" || op == "unignore") {
        patch.user_ignored <- op == "ignore"
        await rest.request(patch.user_ignored ? "PUT" : "DELETE", path + "/ignore")
    } else if (op == "block") {
        await rest.request("PUT", path, {type=2})
        patch.type <- 2
    } else if (op == "unblock" && kind == 2) {
        await rest.request("DELETE", path)
        patch.type <- 0
    } else if (op == "friend" && (kind == 0 || kind == 3)) {
        await rest.request("PUT", path, {})
        patch.type <- kind == 3 ? 1 : 4
    } else throw "Relationship changed. Reopen the member menu."
    if (state.me == null || account != state.me.id) return
    // A gateway event can reach us before the HTTP response.
    if (op == "friend" && state.relationships.get(uid, {}).get("type", 0) == 1) return
    state.update_relationship(patch)
}

async function invite(state, rest, gid, uid) {
    local cid = invite_channel(state, gid, uid)
    if (cid == null) throw "No eligible invite channel in this server."
    local account = state.me.id
    local dm = await direct_channel(state, rest, uid)
    local result = await rest.request("POST", "/channels/" + cid + "/invites", {max_age=86400, max_uses=1, unique=true})
    if (state.me == null || account != state.me.id || result == null || !("code" in result))
        throw "Could not create an invite."
    local sent = await rest.send_message(dm, "https://discord.gg/" + result.code)
    if (sent != null && state.me != null && account == state.me.id && state.append_message(sent))
        state.bus.emit("message_created", sent)
}

async function manage(state, rest, gid, uid, op, value = null) {
    local p = permissions(state, gid, uid)
    local path = "/guilds/" + gid + "/members/"
    local target = member(state, gid, uid)
    local server = state.guilds.get(gid, null)
    local patch = {user_id=uid}
    if (op == "nick" && p.nick) {
        local name = strip(value)
        if (GLib.utf8_strlen(name, -1) > 32) throw "Nicknames can have up to 32 characters."
        patch.nick <- name == "" ? null : name
        await rest.request("PATCH", path + (uid == state.me.id.tostring() ? "@me" : uid), {nick=patch.nick})
    } else if (op == "timeout" && p.timeout) {
        patch.communication_disabled_until <- value ? GLib.DateTime.new_now_utc().add_minutes(10).format_iso8601() : null
        await rest.request("PATCH", path + uid, {communication_disabled_until=patch.communication_disabled_until})
    } else if (op == "kick" && p.kick) {
        await rest.request("DELETE", path + uid)
    } else if (op == "ban" && p.ban) {
        await rest.request("PUT", "/guilds/" + gid + "/bans/" + uid, {delete_message_seconds=0})
    } else if ((op == "grant" || op == "revoke") && p.roles && gid in state.roles &&
               value in state.roles[gid] && editable_role(p, gid, state.roles[gid][value])) {
        await rest.request(op == "grant" ? "PUT" : "DELETE", path + uid + "/roles/" + value)
        target = member(state, gid, uid)
        if (target == null || typeof(target.get("roles", null)) != "array") return
        patch.roles <- clone target.roles
        local i = patch.roles.find(value)
        if (op == "grant" && i == null) patch.roles.append(value)
        if (op == "revoke" && i != null) patch.roles.remove(i)
    } else throw "You cannot make that change. Check your permissions and role order."
    if (state.guilds.get(gid, null) != server || state.me == null) return
    if (member(state, gid, uid) == null && uid != state.me.id.tostring()) return
    if (uid == state.me.id.tostring()) patch.user <- state.me
    if (op == "kick" || op == "ban") {
        delete state.members[gid][uid]
        state.update_voice_member(gid, {user_id=uid})
        state.bus.emit("channels_updated", {guild_id=gid})
    } else state.upsert_member(gid, patch)
    state.bus.emit("members_updated", gid)
    // Role colours update on members_updated. Only nickname changes need
    // to reformat mentions and reply references in message bodies.
    if (op == "nick") state.bus.emit("member_display_changed", gid)
}

return {permissions=permissions, editable_role=editable_role, invite_channel=invite_channel,
        direct_channel=direct_channel, relationship=relationship, invite=invite, manage=manage, higher=higher}
