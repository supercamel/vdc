// src/markdown.nut — Discord Markdown & Mentions to Pango Markup + Timestamps

local GLib = import("GLib")
local Emoji = import("emoji.nut")

// Convert outgoing text only. Preserve code, escaped faces and URL fragments.
local faces = {
    [";)"] = "😉", [";-)"] = "😉", [":)"] = "🙂", [":-)"] = "🙂",
    [":("] = "🙁", [":-("] = "🙁", [":'("] = "😢", ["<3"] = "❤️",
    [":D"] = "😃", [":-D"] = "😃", ["XD"] = "😆", ["xD"] = "😆",
    [":p"] = "😛", [":P"] = "😛", [":-P"] = "😛", [";P"] = "😜",
    [":o"] = "😮", [":O"] = "😮", [":/"] = "😕", [":|"] = "😐"
}

function convert_emoticons(text) {
    local out = [], start = 0, i = 0, n = text.len()
    while (i < n) {
        if (text[i] == '`') {
            local end = i + 1
            while (end < n && text[end] == '`') end++
            local fence = text.slice(i, end)
            local close = text.find(fence, end)
            if (close == null) break
            i = close + fence.len()
            continue
        }
        if (i > 0 && text[i-1] > 32) { i++; continue }
        local pos = text[i] == '\\' ? i + 1 : i
        local matched = false
        foreach (size in [3, 2]) {
            local end = pos + size
            if (end > n || (end < n && text[end] > 32 && ".,!?)]".find(text.slice(end, end+1)) == null)) continue
            local face = text.slice(pos, end)
            if (!(face in faces)) continue
            out.append(text.slice(start, i))
            out.append(pos == i ? faces[face] : face)
            start = i = end
            matched = true
            break
        }
        if (!matched) i++
    }
    out.append(text.slice(start))
    return out.join("")
}

function escape_markup(text) {
    if (text == null) return ""
    local s = text.tostring()
    if (s.len() == 0) return ""
    return GLib.markup_escape_text(s, -1)
}

function format_timestamp(iso_str, short_only = false) {
    if (iso_str == null || iso_str == "") return ""
    try {
        local dt = GLib.DateTime.new_from_iso8601(iso_str, null)
        if (dt == null) return iso_str
        local local_dt = dt.to_local()
        if (short_only) {
            return local_dt.format("%H:%M")
        }
        local now = GLib.DateTime.new_now_local()
        local y1 = local_dt.get_year(), d1 = local_dt.get_day_of_year()
        local y2 = now.get_year(), d2 = now.get_day_of_year()
        if (y1 == y2 && d1 == d2) {
            return "Today at " + local_dt.format("%H:%M")
        }
        if (y1 == y2 && d1 == d2 - 1) {
            return "Yesterday at " + local_dt.format("%H:%M")
        }
        return local_dt.format("%d/%m/%Y %H:%M")
    } catch (e) {
        return iso_str
    }
}

function format_date_divider(iso_str) {
    if (iso_str == null || iso_str == "") return ""
    try {
        local dt = GLib.DateTime.new_from_iso8601(iso_str, null)
        if (dt == null) return ""
        return dt.to_local().format("%B %e, %Y")
    } catch (e) {
        return ""
    }
}

function get_date_key(iso_str) {
    if (iso_str == null || iso_str == "") return ""
    try {
        local dt = GLib.DateTime.new_from_iso8601(iso_str, null)
        if (dt == null) return ""
        return dt.to_local().format("%Y-%m-%d")
    } catch (e) {
        return ""
    }
}

function get_unix_seconds(iso_str) {
    if (iso_str == null || iso_str == "") return 0
    try {
        local dt = GLib.DateTime.new_from_iso8601(iso_str, null)
        if (dt == null) return 0
        return dt.to_unix()
    } catch (e) {
        return 0
    }
}

function format_file_size(bytes) {
    if (bytes == null) return "0 B"
    if (bytes < 1024) return bytes + " B"
    if (bytes < 1024 * 1024) return format("%.1f KB", bytes / 1024.0)
    return format("%.2f MB", bytes / (1024.0 * 1024.0))
}

// Helper: replace all occurrences of delim ... delim with open_tag ... close_tag
function apply_paired(str, delim, open_tag, close_tag) {
    local dlen = delim.len()
    local out = ""
    local i = 0
    local n = str.len()
    while (i < n) {
        local start = str.find(delim, i)
        if (start == null) {
            out += str.slice(i)
            break
        }
        local end = str.find(delim, start + dlen)
        if (end == null || end == start + dlen) {
            out += str.slice(i, start + dlen)
            i = start + dlen
            continue
        }
        // Make sure closing delim doesn't cross a newline for inline styles
        local inner = str.slice(start + dlen, end)
        if (inner.find("\n") != null) {
            out += str.slice(i, start + dlen)
            i = start + dlen
            continue
        }
        out += str.slice(i, start) + open_tag + inner + close_tag
        i = end + dlen
    }
    return out
}

// Replace Discord tokens like <@123>, <#456>, <@&789>, <:name:123>, <t:12345:R>
function resolve_discord_tokens(escaped, state, guild_id, images) {
    local out = ""
    local i = 0
    local n = escaped.len()
    while (i < n) {
        local lt = escaped.find("&lt;", i)
        if (lt == null) {
            out += escaped.slice(i)
            break
        }
        local gt = escaped.find("&gt;", lt + 4)
        if (gt == null) {
            out += escaped.slice(i)
            break
        }
        out += escaped.slice(i, lt)
        local token = escaped.slice(lt + 4, gt)
        local replaced = null

        if (token.len() > 2 && token.slice(0, 2) == "@!") {
            local uid = token.slice(2)
            local name = state != null ? state.get_display_name(uid, guild_id) : uid
            replaced = "<span background=\"#5865f244\" foreground=\"#c9cdfb\" weight=\"bold\">@" + escape_markup(name) + "</span>"
        } else if (token.len() > 5 && token.slice(0, 5) == "@&amp;") {
            local rid = token.slice(5)
            local rname = "role"
            local rcolor = "#c9cdfb"
            if (state != null && guild_id != null && guild_id in state.roles && rid in state.roles[guild_id]) {
                local r = state.roles[guild_id][rid]
                rname = r.name
                if ("color" in r && r.color != null && r.color != 0) {
                    rcolor = format("#%06x", r.color)
                }
            }
            replaced = "<span background=\"#5865f233\" foreground=\"" + rcolor + "\" weight=\"bold\">@" + escape_markup(rname) + "</span>"
        } else if (token.len() > 1 && token.slice(0, 1) == "@") {
            local uid = token.slice(1)
            local name = state != null ? state.get_display_name(uid, guild_id) : uid
            replaced = "<span background=\"#5865f244\" foreground=\"#c9cdfb\" weight=\"bold\">@" + escape_markup(name) + "</span>"
        } else if (token.len() > 1 && token.slice(0, 1) == "#") {
            local cid = token.slice(1)
            local cname = cid
            if (state != null && cid in state.channels && "name" in state.channels[cid]) {
                cname = state.channels[cid].name
            }
            replaced = "<span background=\"#5865f233\" foreground=\"#c9cdfb\" weight=\"bold\">#" + escape_markup(cname) + "</span>"
        } else if (token.len() > 2 && (token.slice(0, 1) == ":" || token.slice(0, 2) == "a:")) {
            local first_colon = token.find(":")
            local second_colon = token.find(":", first_colon + 1)
            if (second_colon != null) {
                local ename = token.slice(first_colon + 1, second_colon)
                local id = token.slice(second_colon + 1)
                if (Emoji.valid_name(ename) && Emoji.valid_id(id)) {
                    if (images != null) {
                        images.append({name=ename, id=id, animated=first_colon == 1})
                        replaced = "<emoji/>"
                    } else replaced = ":" + ename + ":"
                }
            }
        } else if (token.len() > 2 && token.slice(0, 2) == "t:") {
            local rest = token.slice(2)
            local colon = rest.find(":")
            local ts_str = colon != null ? rest.slice(0, colon) : rest
            try {
                local ts = ts_str.tointeger()
                local dt = GLib.DateTime.new_from_unix_local(ts)
                if (dt != null) {
                    replaced = "<span background=\"#ffffff1a\"> " + dt.format("%b %e, %Y %H:%M") + " </span>"
                }
            } catch (e) {}
        }

        if (replaced != null) {
            out += replaced
        } else {
            out += "&lt;" + token + "&gt;"
        }
        i = gt + 4
    }
    return out
}

// Linkify http:// and https:// URLs in escaped text
function linkify_urls(str) {
    local out = ""
    local i = 0
    local n = str.len()
    while (i < n) {
        local p1 = str.find("https://", i)
        local p2 = str.find("http://", i)
        local pos = null
        if (p1 != null && p2 != null) pos = (p1 < p2) ? p1 : p2
        else if (p1 != null) pos = p1
        else if (p2 != null) pos = p2

        if (pos == null) {
            out += str.slice(i)
            break
        }
        // Avoid linkifying inside an existing tag attribute
        if (pos > 0 && (str[pos - 1] == '"' || str[pos - 1] == '=')) {
            out += str.slice(i, pos + 7)
            i = pos + 7
            continue
        }
        local end = pos
        while (end < n) {
            local ch = str[end]
            // Control bytes include the protected inline-code markers.
            if (ch <= 32 || ch == '<' || ch == '>' || ch == '"' || ch == ')') {
                break
            }
            end++
        }
        local url = str.slice(pos, end)
        out += str.slice(i, pos) + "<a href=\"" + url + "\">" + url + "</a>"
        i = end
    }
    return out
}

function format_inline(text, state, guild_id, images) {
    local escaped = escape_markup(text)

    // Protect inline `code` spans using placeholders
    local code_spans = []
    local out = ""
    local i = 0
    local n = escaped.len()
    while (i < n) {
        local start = escaped.find("`", i)
        if (start == null) {
            out += escaped.slice(i)
            break
        }
        local end = escaped.find("`", start + 1)
        if (end == null || end == start + 1) {
            out += escaped.slice(i, start + 1)
            i = start + 1
            continue
        }
        local code = escaped.slice(start + 1, end)
        local idx = code_spans.len()
        code_spans.append("<tt><span background=\"#1e1f22\"> " + code + " </span></tt>")
        out += escaped.slice(i, start) + "\x01CODE" + idx + "\x02"
        i = end + 1
    }

    // Mentions, channels, roles, emojis, timestamps
    out = resolve_discord_tokens(out, state, guild_id, images)

    // Highlight @everyone and @here
    local special_pings = ["@everyone", "@here"]
    foreach (sp in special_pings) {
        local pos = 0
        local rebuilt = ""
        while (pos < out.len()) {
            local hit = out.find(sp, pos)
            if (hit == null) {
                rebuilt += out.slice(pos)
                break
            }
            rebuilt += out.slice(pos, hit) + "<span background=\"#5865f244\" foreground=\"#c9cdfb\" weight=\"bold\">" + sp + "</span>"
            pos = hit + sp.len()
        }
        out = rebuilt
    }

    // URLs
    out = linkify_urls(out)

    // Markdown formatting
    out = apply_paired(out, "***", "<b><i>", "</i></b>")
    out = apply_paired(out, "**", "<b>", "</b>")
    out = apply_paired(out, "__", "<u>", "</u>")
    out = apply_paired(out, "~~", "<s>", "</s>")
    out = apply_paired(out, "*", "<i>", "</i>")
    out = apply_paired(out, "||", "<span background=\"#1e1f22\" foreground=\"#80848e\">", "</span>")

    // Restore inline code spans
    foreach (idx, span in code_spans) {
        local marker = "\x01CODE" + idx + "\x02"
        local pos = out.find(marker)
        if (pos != null) {
            out = out.slice(0, pos) + span + out.slice(pos + marker.len())
        }
    }

    return out
}

function format_lines(chunk, state, guild_id, images) {
    local lines = split(chunk, "\n")
    // Handle empty lines properly since Squirrel split collapses consecutive delimiters
    local result = ""
    local i = 0
    local n = chunk.len()
    local line_start = 0
    local first = true
    while (i <= n) {
        if (i == n || chunk[i] == '\n') {
            local line = chunk.slice(line_start, i)
            if (!first) result += "\n"
            first = false
            if (line.len() >= 4 && line.slice(0, 4) == "### ") {
                result += "<span size=\"large\" weight=\"bold\">" + format_inline(line.slice(4), state, guild_id, images) + "</span>"
            } else if (line.len() >= 3 && line.slice(0, 3) == "## ") {
                result += "<span size=\"x-large\" weight=\"bold\">" + format_inline(line.slice(3), state, guild_id, images) + "</span>"
            } else if (line.len() >= 2 && line.slice(0, 2) == "# ") {
                result += "<span size=\"xx-large\" weight=\"bold\">" + format_inline(line.slice(2), state, guild_id, images) + "</span>"
            } else if (line.len() >= 2 && line.slice(0, 2) == "> ") {
                result += "<span foreground=\"#949ba4\">┃ </span><i>" + format_inline(line.slice(2), state, guild_id, images) + "</i>"
            } else {
                result += format_inline(line, state, guild_id, images)
            }
            line_start = i + 1
        }
        i++
    }
    return result
}

// Convert full Discord markdown message into safe Pango markup
function discord_to_pango(content, state = null, guild_id = null, images = null) {
    if (content == null || content == "") return ""
    if (images != null) content = Emoji.expand(content, state, guild_id)
    local out = ""
    local i = 0
    local n = content.len()

    while (i < n) {
        local fence = content.find("```", i)
        if (fence == null) {
            out += format_lines(content.slice(i), state, guild_id, images)
            break
        }
        if (fence > i) {
            out += format_lines(content.slice(i, fence), state, guild_id, images)
        }
        local close_fence = content.find("```", fence + 3)
        if (close_fence == null) {
            out += format_lines(content.slice(fence), state, guild_id, images)
            break
        }
        local block = content.slice(fence + 3, close_fence)
        // Strip optional language tag on first line
        local nl = block.find("\n")
        local lang = ""
        if (nl != null && nl < 20) {
            lang = block.slice(0, nl)
            block = block.slice(nl + 1)
        }
        // Trim trailing newline inside code block
        if (block.len() > 0 && block[block.len() - 1] == '\n') {
            block = block.slice(0, block.len() - 1)
        }
        local header = (lang.len() > 0) ? ("<span foreground=\"#949ba4\" size=\"small\">" + escape_markup(lang) + "</span>\n") : ""
        out += header + "<tt><span background=\"#1e1f22\" foreground=\"#dbdee1\">" + escape_markup(block) + "</span></tt>"
        i = close_fence + 3
    }

    return out
}

return {
    is_emoticon = @(text) text in faces,
    convert_emoticons = convert_emoticons,
    escape_markup = escape_markup,
    format_timestamp = format_timestamp,
    format_date_divider = format_date_divider,
    get_date_key = get_date_key,
    get_unix_seconds = get_unix_seconds,
    format_file_size = format_file_size,
    discord_to_pango = discord_to_pango,
}
