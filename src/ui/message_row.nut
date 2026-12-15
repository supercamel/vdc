// src/ui/message_row.nut — Rich Discord Message Widget (Markdown, Embeds, Attachments, Reactions, Actions)

local Gtk         = import("Gtk", "4.0")
local Gdk         = import("Gdk", "4.0")
local Pango       = import("Pango")
local MD          = import("../markdown.nut")
local W           = import("widgets.nut")
local MediaPlayer = import("media_player.nut")

local GifView = import("gif_view.nut")
local Viewer = import("image_viewer.nut")
local Inline = import("inline_emoji.nut")

function build_embed_widget(embed, state, guild_id, media, parent_win) {
    local video = embed.get("video", null)
    if (embed.get("type", "") == "gifv" && video != null) {
        local movie = video.get("proxy_url", null)
        if (movie == null) movie = video.get("url", null)
        local thumb = embed.get("thumbnail", null)
        if (movie != null && movie.find("https://") == 0)
            return GifView.inline_gif(media, parent_win, movie, null, thumb != null ? thumb.get("url",null) : null, true)
    }
    local picture = embed.get("image", null)
    if (embed.get("type", "") == "image") {
        if (picture == null) picture = embed.get("thumbnail", null)
        if (picture != null) {
            local source = picture.get("url", null)
            if (source != null && source.find("https://") == 0 && source.tolower().find(".gif") != null)
                return GifView.inline_gif(media, parent_win, source)
        }
    }
    local card = Gtk.Box.new(Gtk.Orientation.vertical, 4)
    card.add_css_class("embed-card")
    card.set_halign(Gtk.Align.start)
    card.set_size_request(280, -1)

    if ("color" in embed && embed.color != null && embed.color != 0) {
        local css = Gtk.CssProvider.new()
        css.load_from_string("box { border-left: 4px solid " + format("#%06x", embed.color) + "; }")
        card.get_style_context().add_provider(css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    }

    if ("author" in embed && embed.author != null && "name" in embed.author && embed.author.name != null) {
        local albl = W.make_label(embed.author.name, "embed-field-name", false)
        albl.set_wrap(true)
        card.append(albl)
    }

    if ("title" in embed && embed.title != null && embed.title != "") {
        local tlbl = Gtk.Label.new("")
        tlbl.set_xalign(0.0)
        tlbl.set_wrap(true)
        tlbl.set_wrap_mode(Pango.WrapMode.word_char)
        tlbl.set_natural_wrap_mode(Gtk.NaturalWrapMode.none)
        tlbl.set_max_width_chars(65)
        tlbl.add_css_class("embed-title")
        if ("url" in embed && embed.url != null && embed.url != "") {
            tlbl.set_markup("<a href=\"" + MD.escape_markup(embed.url) + "\">" + MD.escape_markup(embed.title) + "</a>")
        } else {
            tlbl.set_label(embed.title)
        }
        card.append(tlbl)
    }

    if ("description" in embed && embed.description != null && embed.description != "") {
        card.append(Inline.body(embed.description, state, guild_id, media, "embed-desc", false, 68))
    }

    if ("fields" in embed && typeof(embed.fields) == "array" && embed.fields.len() > 0) {
        local grid = Gtk.Grid.new()
        grid.set_column_spacing(14)
        grid.set_row_spacing(6)
        grid.set_margin_top(4)
        local col = 0
        local row = 0
        foreach (f in embed.fields) {
            local is_inline = ("inline" in f && f.inline == true)
            if (!is_inline && col > 0) {
                col = 0
                row++
            }
            local fbox = Gtk.Box.new(Gtk.Orientation.vertical, 2)
            local fname = W.make_label(("name" in f && f.name != null) ? f.name : "", "embed-field-name", false)
            fname.set_wrap(true)
            fname.set_max_width_chars(is_inline ? 26 : 64)
            fbox.append(fname)

            local value = f.get("value", null)
            fbox.append(Inline.body(value != null ? value : "", state, guild_id, media,
                "embed-field-val", false, is_inline ? 26 : 64))

            if (is_inline) {
                grid.attach(fbox, col, row, 1, 1)
                col++
                if (col >= 3) {
                    col = 0
                    row++
                }
            } else {
                grid.attach(fbox, 0, row, 3, 1)
                col = 0
                row++
            }
        }
        card.append(grid)
    }

    if ("image" in embed && embed.image != null && "url" in embed.image && embed.image.url != null) {
        local img_wrap = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
        img_wrap.set_margin_top(4)
        local img_url = embed.image.url
        media.load_texture(img_url, function(tex) {
            if (tex != null) {
                local btn = Gtk.Button.new()
                btn.add_css_class("icon-btn")
                local pic = Gtk.Picture.new_for_paintable(tex)
                pic.set_size_request(360, 220)
                pic.set_can_shrink(true)
                pic.set_content_fit(Gtk.ContentFit.contain)
                btn.set_child(pic)
                btn.connect("clicked", function() {
                    Viewer.open_viewer(parent_win, media, img_url, tex)
                })
                img_wrap.append(btn)
            }
        })
        card.append(img_wrap)
    }

    if ("video" in embed && embed.video != null && "url" in embed.video && embed.video.url != null) {
        local vurl = embed.video.url
        if (vurl.find(".mp4") != null || vurl.find(".webm") != null || vurl.find(".mov") != null) {
            local vtitle = ("title" in embed && embed.title != null && embed.title != "") ? embed.title : "Embedded Video"
            card.append(MediaPlayer.build_video_player(vurl, vtitle, 0, media, parent_win))
        }
    }

    if ("footer" in embed && embed.footer != null && "text" in embed.footer && embed.footer.text != null) {
        local flbl = W.make_label(embed.footer.text, "embed-footer", false)
        flbl.set_margin_top(4)
        card.append(flbl)
    }

    return card
}

function build_attachment_widget(att, media, parent_win) {
    local url = ("url" in att && att.url != null) ? att.url : ""
    local fname = ("filename" in att && att.filename != null) ? att.filename : "attachment"
    local ctype = ("content_type" in att && att.content_type != null) ? att.content_type : ""
    local size_bytes = ("size" in att && att.size != null) ? att.size : 0
    local low = fname.tolower()

    local is_image = (ctype.find("image/") == 0) ||
                     (low.find(".png") != null) ||
                     (low.find(".jpg") != null) ||
                     (low.find(".jpeg") != null) ||
                     (low.find(".webp") != null) ||
                     (low.find(".gif") != null)

    local is_video = (ctype.find("video/") == 0) ||
                     (low.find(".mp4") != null) ||
                     (low.find(".webm") != null) ||
                     (low.find(".mov") != null) ||
                     (low.find(".mkv") != null) ||
                     (low.find(".m4v") != null)

    local is_audio = (ctype.find("audio/") == 0) ||
                     (low.find(".mp3") != null) ||
                     (low.find(".ogg") != null) ||
                     (low.find(".opus") != null) ||
                     (low.find(".wav") != null) ||
                     (low.find(".flac") != null) ||
                     (low.find(".m4a") != null) ||
                     (low.find(".aac") != null)

    if (is_video && url.find("http") == 0) {
        return MediaPlayer.build_video_player(url, fname, size_bytes, media, parent_win)
    }

    if (is_audio && url.find("http") == 0) {
        return MediaPlayer.build_audio_player(url, fname, size_bytes, media)
    }

    if ((ctype=="image/gif" || low.find(".gif")!=null) && url.find("https://")==0)
        return GifView.inline_gif(media, parent_win, url, fname)
    if (is_image && url.find("http") == 0) {
        local holder = Gtk.Box.new(Gtk.Orientation.vertical, 4)
        holder.set_halign(Gtk.Align.start)
        local loading = W.make_label("🖼 Loading " + fname + "...", "msg-time")
        holder.append(loading)

        media.load_texture(url, function(tex) {
            W.clear_box(holder)
            if (tex != null) {
                local btn = Gtk.Button.new()
                btn.add_css_class("icon-btn")
                local pic = Gtk.Picture.new_for_paintable(tex)
                pic.set_size_request(340, 220)
                pic.set_can_shrink(true)
                pic.set_content_fit(Gtk.ContentFit.contain)
                btn.set_child(pic)
                btn.connect("clicked", function() {
                    Viewer.open_viewer(parent_win, media, url, tex, fname)
                })
                holder.append(btn)
            } else {
                local link = Gtk.Button.new_with_label("🖼 " + fname)
                link.add_css_class("attach-card")
                link.connect("clicked", function() { W.open_uri(url) })
                holder.append(link)
            }
        })
        return holder
    }

    // Generic file card
    local card = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
    card.add_css_class("attach-card")
    card.set_halign(Gtk.Align.start)

    local icon = Gtk.Label.new("📎")
    card.append(icon)

    local info = Gtk.Box.new(Gtk.Orientation.vertical, 2)
    info.append(W.make_label(fname, "embed-title", true))
    local sz = ("size" in att && att.size != null) ? MD.format_file_size(att.size) : ""
    if (sz != "") info.append(W.make_label(sz, "msg-time"))
    card.append(info)

    local open_btn = Gtk.Button.new_with_label("Open")
    open_btn.add_css_class("secondary-btn")
    open_btn.connect("clicked", function() { W.open_uri(url) })
    card.append(open_btn)

    return card
}

function make_action_bar(msg, is_me, actions) {
    // Floating hover action bar (top-right)
    local action_bar = Gtk.Box.new(Gtk.Orientation.horizontal, 2)
    action_bar.add_css_class("msg-actions")
    action_bar.set_halign(Gtk.Align.end)
    action_bar.set_valign(Gtk.Align.start)
    action_bar.set_margin_end(16)
    action_bar.set_margin_top(2)
    action_bar.set_visible(false)

    local react_btn = Gtk.Button.new_with_label("☺")
    react_btn.add_css_class("msg-action-btn")
    react_btn.set_tooltip_text("Add Reaction")
    local msg_copy = msg
    react_btn.connect("clicked", function() {
        local pop = W.make_emoji_popover(react_btn, function(em) {
            actions.toggle_reaction(msg_copy, em, em, null, false)
        })
        pop.popup()
    })
    action_bar.append(react_btn)

    local reply_btn = Gtk.Button.new_with_label("↩")
    reply_btn.add_css_class("msg-action-btn")
    reply_btn.set_tooltip_text("Reply")
    reply_btn.connect("clicked", function() {
        actions.start_reply(msg_copy)
    })
    action_bar.append(reply_btn)

    local pin_btn = Gtk.Button.new_with_label("📌")
    pin_btn.add_css_class("msg-action-btn")
    pin_btn.set_tooltip_text(("pinned" in msg && msg.pinned) ? "Unpin Message" : "Pin Message")
    pin_btn.connect("clicked", function() {
        actions.toggle_pin(msg_copy)
    })
    action_bar.append(pin_btn)

    local copy_btn = Gtk.Button.new_with_label("📋")
    copy_btn.add_css_class("msg-action-btn")
    copy_btn.set_tooltip_text("Copy Text")
    copy_btn.connect("clicked", function() {
        W.copy_to_clipboard(("content" in msg_copy && msg_copy.content != null) ? msg_copy.content : "")
    })
    action_bar.append(copy_btn)

    if (is_me) {
        local edit_btn = Gtk.Button.new_with_label("✎")
        edit_btn.add_css_class("msg-action-btn")
        edit_btn.set_tooltip_text("Edit Message")
        edit_btn.connect("clicked", function() {
            actions.start_edit(msg_copy)
        })
        action_bar.append(edit_btn)

        local del_btn = Gtk.Button.new_with_label("🗑")
        del_btn.add_css_class("msg-action-btn")
        del_btn.add_css_class("danger")
        del_btn.set_tooltip_text("Delete Message")
        del_btn.connect("clicked", function() {
            actions.delete_message(msg_copy)
        })
        action_bar.append(del_btn)
    }

    return action_bar

}

// A cached chat can be mapped again after its guild's roles have changed.
// Only listen while the label is displayed. Updating it leaves scroll,
// message selection, media and the composer untouched.
function author_label(state, actions, msg, gid, uid) {
    local label = W.make_label("", "msg-author")
    local name = null, color = null
    local refresh = function(changed_gid) {
        if (changed_gid != gid) return
        local next_name = state.get_display_name(uid, gid)
        local next_color = state.get_role_color_hex(uid, gid)
        if (name == next_name && color == next_color) return
        name = next_name
        color = next_color
        if (color == null) label.set_text(name)
        else label.set_markup("<span foreground=\"" + color + "\">" + MD.escape_markup(name) + "</span>")
    }
    refresh(gid)
    if (gid == null) return label
    label.connect("map", function() {
        refresh(gid)
        state.bus.on("members_updated", refresh)
        state.bus.on("guilds_updated", refresh)
        if ("lookup_author" in actions && msg.get("channel_id", null) != null &&
            msg.get("webhook_id", null) == null && uid != "0")
            actions.lookup_author(gid, msg.channel_id.tostring(), uid)
    })
    label.connect("unmap", function() {
        state.bus.off("members_updated", refresh)
        state.bus.off("guilds_updated", refresh)
    })
    return label
}

function visible_message_row(msg, grouped, state, media, actions, parent_win) {
    local overlay = Gtk.Overlay.new()
    local outer = Gtk.Box.new(Gtk.Orientation.vertical, 2)
    outer.add_css_class("msg-row")
    if (grouped) outer.add_css_class("grouped")
    else outer.add_css_class("first-in-group")

    local guild_id = ("guild_id" in msg && msg.guild_id != null) ? msg.guild_id.tostring() : state.selected_guild_id
    local author = ("author" in msg && msg.author != null) ? msg.author : { id = "0", username = "Unknown" }
    local author_id = ("id" in author) ? author.id.tostring() : "0"
    local is_me = (state.me != null && "id" in state.me && state.me.id.tostring() == author_id)
    if (is_me) outer.add_css_class("own-message")

    // Highlight if current user is mentioned
    local mentioned = ("mention_everyone" in msg && msg.mention_everyone == true)
    if (!mentioned && state.me != null && "mentions" in msg && typeof(msg.mentions) == "array") {
        foreach (u in msg.mentions) {
            if (u != null && "id" in u && u.id.tostring() == state.me.id.tostring()) {
                mentioned = true
                break
            }
        }
    }
    if (mentioned) outer.add_css_class("mentioned")

    // Reply reference header
    if ("referenced_message" in msg && msg.referenced_message != null) {
        local ref = msg.referenced_message
        local ref_author = ("author" in ref && ref.author != null) ? state.get_display_name(ref.author.id, guild_id) : "Unknown"
        local ref_text = ("content" in ref && ref.content != null && ref.content != "") ? ref.content : "[Attachment / Embed]"
        if (ref.get("author", null) != null && state.hidden_author(ref.author.id.tostring())) ref_text = "Hidden message"
        ref_text = W.preview_text(ref_text, 80)
        local rbox = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        rbox.add_css_class("msg-reply-ref")
        rbox.set_margin_start(14)
        rbox.append(Gtk.Label.new("╭─"))
        local rlbl = W.make_label("@" + ref_author + ": " + ref_text, null, true)
        rlbl.set_single_line_mode(true)
        rbox.append(rlbl)
        outer.append(rbox)
    }

    // Let the wrapped text take the remaining width before measuring its
    // height. GtkBox's reverse measurement can disagree on mixed-font lines.
    local row = Gtk.Grid.new()
    row.set_column_spacing(12)
    row.set_valign(Gtk.Align.start)

    // Left column: Avatar (clickable to open profile) or compact timestamp spacer
    if (!grouped) {
        local av_btn = Gtk.Button.new()
        av_btn.add_css_class("msg-avatar")
        av_btn.add_css_class("icon-btn")
        av_btn.set_valign(Gtk.Align.start)
        local av = W.make_avatar(media, author, state.config.compact_mode ? 28 : 40, null)
        av_btn.set_child(av)
        local author_copy = author
        local gid_copy = guild_id
        av_btn.connect("clicked", function() {
            W.open_user_profile_popover(av_btn, author_copy, null, gid_copy, state, media, actions)
        })
        row.attach(av_btn, 0, 0, 1, 1)
    } else {
        local spacer = Gtk.Label.new(MD.format_timestamp(("timestamp" in msg) ? msg.timestamp : "", true))
        spacer.set_size_request(state.config.compact_mode ? 28 : 40, -1)
        spacer.add_css_class("msg-time")
        spacer.set_xalign(1.0)
        spacer.set_valign(Gtk.Align.start)
        row.attach(spacer, 0, 0, 1, 1)
    }

    // Right column: Header + Body + Embeds + Attachments + Reactions
    local content_col = Gtk.Box.new(Gtk.Orientation.vertical, 3)
    content_col.set_hexpand(true)

    if (!grouped) {
        local hbox = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        local name_btn = Gtk.Button.new()
        name_btn.add_css_class("msg-name")
        name_btn.add_css_class("icon-btn")
        name_btn.set_valign(Gtk.Align.center)
        name_btn.set_child(author_label(state, actions, msg, guild_id, author_id))
        local author_copy2 = author
        local gid_copy2 = guild_id
        name_btn.connect("clicked", function() {
            W.open_user_profile_popover(name_btn, author_copy2, null, gid_copy2, state, media, actions)
        })
        hbox.append(name_btn)

        if ("bot" in author && author.bot == true) {
            local bot_lbl = Gtk.Label.new("APP")
            bot_lbl.add_css_class("msg-bot-tag")
            bot_lbl.set_valign(Gtk.Align.center)
            hbox.append(bot_lbl)
        }

        local ts_lbl = W.make_label(MD.format_timestamp(("timestamp" in msg) ? msg.timestamp : ""), "msg-time")
        ts_lbl.set_valign(Gtk.Align.end)
        hbox.append(ts_lbl)

        if ("pinned" in msg && msg.pinned == true) {
            local pin_lbl = W.make_label("📌", "msg-time")
            pin_lbl.set_tooltip_text("Pinned message")
            hbox.append(pin_lbl)
        }

        content_col.append(hbox)
    }

    // Message body text
    local body_text = ("content" in msg && msg.content != null) ? msg.content : ""
    if (body_text.len() > 0) {
        local edited = msg.get("edited_timestamp", null)
        content_col.append(Inline.body(body_text, state, guild_id, media, "msg-body", edited != null && edited != ""))
    }

    // Attachments
    if ("attachments" in msg && typeof(msg.attachments) == "array") {
        foreach (att in msg.attachments) {
            if (att != null) {
                content_col.append(build_attachment_widget(att, media, parent_win))
            }
        }
    }

    // Embeds
    if ("embeds" in msg && typeof(msg.embeds) == "array") {
        foreach (emb in msg.embeds) {
            if (emb != null) {
                content_col.append(build_embed_widget(emb, state, guild_id, media, parent_win))
            }
        }
    }

    // Reactions (use horizontal Gtk.Box rows instead of Gtk.FlowBox to avoid GTK4 height-for-width GtkBox warnings)
    if ("reactions" in msg && typeof(msg.reactions) == "array" && msg.reactions.len() > 0) {
        local rwrap = Gtk.Box.new(Gtk.Orientation.vertical, 4)
        rwrap.set_margin_top(2)
        rwrap.set_halign(Gtk.Align.start)

        local rrow = null
        foreach (idx, r in msg.reactions) {
            if (idx % 8 == 0) {
                rrow = Gtk.Box.new(Gtk.Orientation.horizontal, 4)
                rrow.set_halign(Gtk.Align.start)
                rwrap.append(rrow)
            }
            local ename = (r != null && "emoji" in r && r.emoji != null && "name" in r.emoji) ? r.emoji.name : "👍"
            local eid = (r != null && "emoji" in r && r.emoji != null && "id" in r.emoji) ? r.emoji.id : null
            local cnt = ("count" in r && r.count != null) ? r.count : 1
            local me_reacted = ("me" in r && r.me == true)

            if (ename == null) ename = "emoji"
            local pill = Gtk.Button.new()
            if (eid != null) {
                local content = Gtk.Box.new(Gtk.Orientation.horizontal, 4)
                content.append(Inline.icon(media, {id=eid, name=ename, animated=r.emoji.get("animated", false)}, 18))
                content.append(Gtk.Label.new(cnt.tostring()))
                pill.set_child(content)
            } else pill.set_label(ename + " " + cnt)
            pill.add_css_class("reaction-pill")
            if (me_reacted) pill.add_css_class("reacted")

            local emoji_api = (eid != null) ? (ename + ":" + eid.tostring()) : ename
            local msg_ref = msg
            local reacted_copy = me_reacted
            pill.connect("clicked", function() {
                actions.toggle_reaction(msg_ref, emoji_api, ename, eid, reacted_copy)
            })
            rrow.append(pill)
        }
        content_col.append(rwrap)
    }

    row.attach(content_col, 1, 0, 1, 1)
    outer.append(row)
    overlay.set_child(outer)

    // Most rows are never hovered. Create their action buttons on first use.
    local action_bar = null
    local motion = Gtk.EventControllerMotion.new()
    motion.connect("enter", function(x, y) {
        if (action_bar == null) {
            action_bar = make_action_bar(msg, is_me, actions)
            overlay.add_overlay(action_bar)
        }
        action_bar.set_visible(true)
    })
    motion.connect("leave", function() { if (action_bar != null) action_bar.set_visible(false) })
    overlay.add_controller(motion)

    return overlay
}

function build_message_row(msg, grouped, state, media, actions, parent_win) {
    local uid = msg.get("author", null) != null ? msg.author.id.tostring() : null
    if (uid == null || !state.hidden_author(uid))
        return visible_message_row(msg, grouped, state, media, actions, parent_win)
    local box = Gtk.Box.new(Gtk.Orientation.vertical, 0)
    local show = Gtk.Button.new_with_label(state.relationships[uid].get("type", 0) == 2 ?
        "Blocked message · Show" : "Ignored message · Show")
    show.add_css_class("channel-row")
    show.connect("clicked", function() {
        box.remove(show)
        box.append(visible_message_row(msg, false, state, media, actions, parent_win))
    })
    box.append(show)
    return box
}

return {
    build_message_row = build_message_row,
}
