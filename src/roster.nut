// The visible channel list is ordered by Discord. It includes group headers,
// and can differ from the guild-wide cache used by messages and profiles.
local GLib = import("GLib")

// Chat may be open without a roster, or its authors may be on a later page.
// Batch only missing authors for the current channel. A short cooldown also
// covers users who have left the server and never return a membership.
function author_lookup(gateway) {
    local state = gateway.state
    local pending = {}, recent = {}, timer = 0
    local clear = function(_) {
        if (timer) sqgi.source_remove(timer)
        timer = 0
        pending.clear()
        recent.clear()
    }
    state.bus.on("data_reset", clear)
    state.bus.on("connection_changed", clear)
    local missing = function(gid, uid) {
        return typeof(state.members.get(gid, {}).get(uid, {}).get("roles", null)) != "array"
    }
    local flush = null
    flush = function() {
        timer = 0
        local gid = state.selected_guild_id
        if (gid == null || !(gid in state.guilds) || state.mode != "connected" || gateway.ws == null) {
            pending.clear()
            return false
        }
        local ids = [], now = GLib.get_monotonic_time()
        foreach (key, until in clone recent) if (until <= now) delete recent[key]
        foreach (uid, request in clone pending) {
            delete pending[uid]
            if (gid != request.gid || state.selected_channel_id != request.cid ||
                (gid + "/" + uid) in recent || !missing(gid, uid)) continue
            ids.append(uid)
            if (ids.len() == 100) break
        }
        if (ids.len() && gateway._send_json({op=8, d={guild_id=gid, user_ids=ids}})) {
            foreach (uid in ids) recent[gid + "/" + uid] <- now + 30000000
        }
        if (pending.len()) timer = sqgi.timeout_add(500, flush)
        return false
    }
    return function(gid, cid, uid) {
        if (state.mode != "connected" || gid == null || gid != state.selected_guild_id ||
            cid != state.selected_channel_id || !missing(gid, uid)) return
        pending[uid] <- {gid=gid, cid=cid}
        if (!timer) timer = sqgi.timeout_add(180, flush)
    }
}

function current(state, view) {
    return view != null && state.show_members && state.selected_guild_id == view.gid &&
        state.selected_channel_id == view.cid && view.gid in state.guilds
}

function subscribe(gateway, more=false, reset=false) {
    local state = gateway.state
    if (state.mode != "connected" || gateway.ws == null) return
    local gid = state.selected_guild_id, cid = state.selected_channel_id
    local old = state.roster
    if (more && !current(state, old)) return
    if (!more && !reset && current(state, old)) return
    local changes = {}
    if (!more) {
        state.roster = null
        if (old != null && !old.bot && old.gid in state.guilds)
            changes[old.gid] <- {channels={}}
    }
    if (state.show_members && gid != null && gid in state.guilds && cid != null &&
        cid in state.channels && state.channels[cid].get("guild_id", null) == gid) {
        if (!more) {
            state.roster = {gid=gid, cid=cid, bot=gateway.auth_type=="bot", id=null,
                slots=[], synced=false, total=0, next_page=0, pending=null, failed=false}
        }
        local view = state.roster
        if (view.bot) {
            if (!more && gateway.bot_privileged_intents) gateway.request_guild_members(gid, 0)
            return
        }
        if (view.pending != null || (view.synced && view.next_page >= view.total)) return
        local start = view.next_page
        // Retain the first page and one adjacent page for live updates.
        local ranges = [[0,99]]
        if (start > 100) ranges.append([start-100,start-1])
        if (start > 0) ranges.append([start,start+99])
        changes[gid] <- {typing=true, activities=true, threads=true, channels={[cid]=ranges}}
        view.pending = start
        view.failed = false
        state.bus.emit("members_updated", gid)
        sqgi.timeout_add(8000, function() {
            if (state.roster == view && current(state, view) && view.pending == start) {
                view.pending = null
                view.failed = true
                state.bus.emit("members_updated", gid)
            }
            return false
        })
    }
    if (changes.len()) gateway._send_json({op=37, d={subscriptions=changes}})
}

function normalize(state, gid, row) {
    if (typeof(row) != "table") return null
    if ("group" in row) {
        local group = row.group
        if (typeof(group) != "table" || group.get("id", null) == null) return null
        return {id=group.id.tostring(), count=group.get("count", null)}
    }
    local member = row.get("member", null)
    local uid = state.upsert_member(gid, member)
    if (uid == null) return null
    local p = member.get("presence", null)
    if (p != null) state.presences[uid] <- {status=p.get("status","offline"), activities=p.get("activities",[])}
    return uid
}

function update(state, data) {
    local view = state.roster
    if (!current(state, view) || view.bot || data.get("guild_id",null) != view.gid) return
    local list_id = data.get("id",null)
    if (view.id != null && list_id != view.id) return
    local slots = view.slots
    // SYNC rows can contain only a group ID. The counts arrive separately
    // and can change without a replacement header in the current page.
    local groups = data.get("groups", null)
    local has_groups = typeof(groups) == "array" && groups.len() > 0
    local total = null
    if (has_groups) {
        local counts = {}, size = groups.len()
        foreach (group in groups) {
            if (typeof(group) != "table" || group.get("id", null) == null) continue
            local count = group.get("count", null)
            if (typeof(count) != "integer" || count < 0) continue
            counts[group.id.tostring()] <- count
            size += count
        }
        view.group_counts <- counts
        if (counts.len() == groups.len()) total = size
    }
    local changed = has_groups && view.synced
    foreach (op in data.get("ops", [])) {
        if (op.op == "SYNC") {
            local start = op.range[0]
            if (start < 0 || start > view.next_page || start > slots.len()) continue
            view.id = list_id
            view.synced = true
            local index = start
            foreach (row in op.items) {
                local item = normalize(state, view.gid, row)
                if (index < slots.len()) slots[index] = item
                else slots.append(item)
                index++
            }
            if (start == view.next_page) {
                view.pending = null
                view.failed = false
                view.next_page = op.range[1]+1
                if (total == null) view.total = index == view.next_page ? index+1 : index
            }
        } else if (op.op == "INVALIDATE") {
            // The server stops updating ranges we just scrolled past.
            if (op.range[0] != view.pending) continue
            view.pending = null
            view.failed = true
        } else {
            local index = op.get("index",-1)
            if (!view.synced || index < 0 || index > slots.len()) continue
            if (op.op == "INSERT") slots.insert(index, normalize(state, view.gid, op.item))
            else if (index >= slots.len()) continue
            else if (op.op == "UPDATE") slots[index] = normalize(state, view.gid, op.item)
            else if (op.op == "DELETE") slots.remove(index)
            else continue
        }
        changed = true
    }
    if (changed) {
        if (total != null) {
            view.total = total
            if (total < slots.len()) slots.resize(total)
        } else {
            // A member count excludes headers. Never trim received rows on
            // incomplete metadata or interpret an absent count as zero.
            local members = data.get("member_count", null)
            if (typeof(members) == "integer" && members >= 0) {
                local headers = has_groups ? groups.len() : 0
                if (!has_groups) foreach (slot in slots) if (typeof(slot) == "table") headers++
                view.total = members + headers
            }
            if (view.total < slots.len()) view.total = slots.len()
        }
        state.bus.emit("members_updated", view.gid)
    }
}

return {subscribe=subscribe, update=update, current=current, author_lookup=author_lookup}
