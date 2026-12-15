// Search locally, including the current server's usable custom emoji.
local data = import("emoji_data.nut")
local aliases = {
    ["😀"]="grinning", ["😃"]="smiley", ["😄"]="smile happy", ["😁"]="grin",
    ["😆"]="laughing satisfied", ["😅"]="sweat_smile", ["😂"]="joy lol tears",
    ["🤣"]="rofl lmao", ["🙂"]="slight_smile", ["😉"]="wink", ["🥰"]="smiling_hearts",
    ["😍"]="heart_eyes", ["😏"]="smirk", ["😎"]="sunglasses cool", ["😢"]="cry sad",
    ["😭"]="sob", ["😡"]="rage angry", ["🥺"]="pleading", ["😱"]="scream",
    ["😳"]="flushed", ["😜"]="stuck_out_tongue_winking_eye", ["😘"]="kissing_heart",
    ["🤔"]="thinking hmm", ["🤗"]="hug", ["😬"]="grimacing", ["😴"]="sleeping",
    ["❤️"]="heart love", ["👍"]="thumbsup +1 yes", ["👎"]="thumbsdown -1 no",
    ["🙏"]="pray thanks", ["🙌"]="raised_hands", ["👋"]="wave hello bye",
    ["👏"]="clap", ["👌"]="ok_hand", ["💯"]="100", ["🎉"]="tada party celebrate",
    ["💩"]="poop shit", ["💧"]="drop", ["🔥"]="fire lit", ["✅"]="white_check_mark",
    ["❌"]="x", ["💥"]="boom", ["🤷"]="shrug", ["🤦"]="facepalm", ["✨"]="sparkles"
}
local catalog = []

function valid_name(name) {
    if (name.len() == 0 || name.len() > 32) return false
    foreach (c in name) {
        if (!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_')) return false
    }
    return true
}

function valid_id(id) {
    if (id.len() == 0 || id.len() > 20) return false
    foreach (c in id) if (c < '0' || c > '9') return false
    return true
}

function usable(e, roles) {
    if (e == null || !e.get("available", true) || !e.get("id", null) || !e.get("name", null)) return false
    local allowed = e.get("roles", null)
    if (typeof allowed != "array" || !allowed.len()) return true
    if (roles != null) foreach (rid in roles) if (allowed.find(rid) != null) return true
    return false
}

function token(e) {
    return (e.get("animated", false) ? "<a:" : "<:") + e.name + ":" + e.id + ">"
}

// Also handle complete shortcodes pasted into the composer or sent as text.
// Only expand an exact name from this guild, never guess an external ID.
function expand(text, state, gid) {
    if (gid == null || state == null || !(gid in state.guilds) || text.find(":") == null) return text
    local custom = state.guilds[gid].get("emojis", null)
    if (typeof custom != "array" || !custom.len()) return text
    local parts = [], start = 0, i = 0
    while (i < text.len()) {
        if (text[i] == '`') {
            local end = i + 1
            while (end < text.len() && text[end] == '`') end++
            local fence = text.slice(i, end)
            local close = text.find(fence, end)
            if (close == null) break
            i = close + fence.len()
            continue
        }
        if (text[i] != ':' || (i > 0 && text[i-1] > 32 && "([*!~:".find(text.slice(i-1, i)) == null)) {
            i++
            continue
        }
        local end = text.find(":", i+1)
        if (end == null) break
        local name = text.slice(i+1, end)
        if (!valid_name(name)) { i++; continue }
        local match = null
        foreach (e in custom) {
            if (e != null && e.get("name", null) && e.name.tolower() == name.tolower() && usable(e, state.my_role_ids(gid))) {
                match = e
                if (e.name == name) break
            }
        }
        if (match == null) { i++; continue }
        parts.append(text.slice(start, i))
        parts.append(token(match))
        start = i = end + 1
    }
    if (!start) return text
    parts.append(text.slice(start))
    return parts.join("")
}

function search(query, state, limit = 5) {
    // Rank exact names first, then prefixes, whole word starts and substrings.
    local buckets = [[], [], [], []]
    local add = function(rank, name, value, id = null) {
        if (buckets[rank].len() < limit)
            buckets[rank].append({kind="emoji", display=name, insert_text=value, id=id})
    }
    if (query == "") {
        foreach (glyph in ["👍","❤️","😂","🔥","🎉"])
            add(0, split(aliases[glyph], " ")[0], glyph)
        return buckets[0]
    }
    if (catalog.len() == 0) {
        foreach (line in split(strip(data), "\n")) {
            local parts = split(line, " ")
            local glyph = parts[0], name = parts[1]
            local names = glyph in aliases ? split(aliases[glyph], " ") : []
            names.append(name)
            catalog.append({glyph=glyph, names=names})
        }
    }
    local q = query.tolower()
    local rank_for = function(name) {
        if (name == q) return 0
        local pos = name.find(q)
        if (pos == null) return 4
        return pos == 0 ? 1 : (name[pos-1] == '_' ? 2 : 3)
    }
    local gid = state.selected_guild_id
    local custom = gid != null && gid in state.guilds ? state.guilds[gid].get("emojis", null) : null
    if (typeof custom == "array") {
        local roles = state.my_role_ids(gid)
        foreach (e in custom) {
            if (!usable(e, roles)) continue
            local rank = rank_for(e.name.tolower())
            if (rank == 4) continue
            add(rank, e.name, token(e), e.id)
        }
    }
    foreach (item in catalog) {
        local best = 4, matched = null
        foreach (name in item.names) {
            local rank = rank_for(name)
            if (rank < best) { best = rank; matched = name }
        }
        if (matched != null) add(best, matched, item.glyph)
    }
    local results = []
    foreach (bucket in buckets) foreach (item in bucket) {
        results.append(item)
        if (results.len() == limit) return results
    }
    return results
}

return {search=search, expand=expand, valid_name=valid_name, valid_id=valid_id}
