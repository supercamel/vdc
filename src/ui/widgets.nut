// src/ui/widgets.nut — Shared GTK 4 helper widgets for VDC

local Gtk   = import("Gtk", "4.0")
local Gdk   = import("Gdk", "4.0")
local GLib  = import("GLib")
local Gio   = import("Gio")
local GObject = import("GObject")
local Pango = import("Pango")
local MD    = import("../markdown.nut")

local QUICK_EMOJIS = [
    "👍", "❤️", "😂", "🔥", "🎉", "🚀", "👀", "😢",
    "😮", "🤔", "💯", "✅", "❌", "🙏", "😎", "🥳",
    "💀", "👏", "🤝", "⚡", "🌟", "🎵", "💻", "🐛"
]

// Split large widget trees across main-loop turns. A navigation event can
// invalidate pending rows without ever adding them to the next view.
function render_batches(items, current, render, after = null) {
    local index = 0
    local step = function() {
        if (!current()) return false
        local until = GLib.get_monotonic_time() + 4000
        while (index < items.len()) {
            render(items[index++])
            if (items.len() > 4 && GLib.get_monotonic_time() >= until) break
        }
        local more = index < items.len()
        if (after != null) after(more)
        return more
    }
    if (step()) sqgi.timeout_add(10, step)
}

// SQGI keeps signal closures alive until their GObject is destroyed. A
// callback that captures its own widget (or an ancestor) prevents that.
// BindingGroup.source is a weak GObject reference, independent of the
// lifetime of the Squirrel wrapper. Resolve it only while handling the event.
function weak_object(obj) {
    local group = GObject.BindingGroup.new()
    group.set_source(obj)
    return @() group.source
}

function clear_box(box) {
    local child = box.get_first_child()
    while (child != null) {
        local next = child.get_next_sibling()
        box.remove(child)
        child = next
    }
}

function open_uri(uri) {
    if (uri == null || uri == "") return
    try {
        Gio.AppInfo.launch_default_for_uri(uri, null)
    } catch (e) {
        print("[ui] failed to open uri " + uri + ": " + e + "\n")
    }
}

function copy_to_clipboard(text) {
    if (text == null) return
    try {
        local display = Gdk.Display.get_default()
        if (display != null) {
            local cb = display.get_clipboard()
            local bytes = GLib.Bytes.new(text.tostring())
            local provider = Gdk.ContentProvider.new_for_bytes("text/plain;charset=utf-8", bytes)
            cb.set_content(provider)
        }
    } catch (e) {
        print("[ui] clipboard error: " + e + "\n")
    }
}

function make_status_dot(status) {
    local dot = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
    dot.add_css_class("status-dot")
    if (status == "online") dot.add_css_class("status-online")
    else if (status == "idle") dot.add_css_class("status-idle")
    else if (status == "dnd") dot.add_css_class("status-dnd")
    else dot.add_css_class("status-offline")
    dot.set_halign(Gtk.Align.end)
    dot.set_valign(Gtk.Align.end)
    return dot
}

// Create a circular avatar (with optional presence dot overlay) that async-loads CDN image
function make_avatar(media, user, size = 36, status = null) {
    local overlay = Gtk.Overlay.new()
    overlay.set_size_request(size, size)
    overlay.set_halign(Gtk.Align.center)
    overlay.set_valign(Gtk.Align.center)

    local uid = (user != null && "id" in user) ? user.id.tostring() : "0"
    local display_name = "?"
    if (user != null) {
        if ("global_name" in user && user.global_name != null && user.global_name != "") display_name = user.global_name
        else if ("username" in user && user.username != null) display_name = user.username
    }

    local fallback = Gtk.Label.new(media.monogram(display_name))
    fallback.set_size_request(size, size)
    fallback.add_css_class("avatar-circle")
    fallback.add_css_class("av-bg-" + media.color_index_for_id(uid))

    overlay.set_child(fallback)

    local url = media.avatar_url(user, size <= 40 ? 64 : 128)
    if (url != null) {
        media.load_texture(url, function(tex) {
            if (tex != null) {
                local img = Gtk.Image.new_from_paintable(tex)
                img.set_pixel_size(size)
                img.set_size_request(size, size)
                img.set_overflow(Gtk.Overflow.hidden)
                img.add_css_class("av-img")
                overlay.set_child(img)
            }
        })
    }

    if (status != null) {
        overlay.add_overlay(make_status_dot(status))
    }

    return overlay
}

function make_label(text, css_class = null, ellipsize = false) {
    local lbl = Gtk.Label.new(text != null ? text.tostring() : "")
    lbl.set_xalign(0.0)
    if (css_class != null) lbl.add_css_class(css_class)
    if (ellipsize) lbl.set_ellipsize(Pango.EllipsizeMode.end)
    return lbl
}

function preview_text(text, limit) {
    if (text.len() <= limit || GLib.utf8_strlen(text, -1) <= limit) return text
    return GLib.utf8_substring(text, 0, limit) + "…"
}

// These popovers are rebuilt for each click. GtkButton only manages its own child.
function attach_popover(pop, parent) {
    pop.set_parent(parent)
    // A refresh can remove the anchor while its popover is still open.
    local unmap_id = parent.connect("unmap", function() { pop.popdown() })
    local closed_id = 0
    closed_id = pop.connect("closed", function() {
        parent.disconnect(unmap_id)
        pop.disconnect(closed_id)
        // Drop button callbacks that capture the popover, then let GTK finish
        // processing the pointer leave before destroying the popup surface.
        sqgi.timeout_add(1, function() {
            pop.set_child(null)
            if (pop.get_parent() != null) pop.unparent()
            if (parent.get_mapped()) parent.trigger_tooltip_query()
            return false
        })
    })
}

function make_emoji_popover(parent_btn, on_pick) {
    local pop = Gtk.Popover.new()
    local grid = Gtk.Grid.new()
    grid.set_row_spacing(4)
    grid.set_column_spacing(4)
    grid.set_margin_top(6)
    grid.set_margin_bottom(6)
    grid.set_margin_start(6)
    grid.set_margin_end(6)

    foreach (idx, em in QUICK_EMOJIS) {
        local btn = Gtk.Button.new_with_label(em)
        btn.add_css_class("icon-btn")
        local emoji_copy = em
        btn.connect("clicked", function() {
            pop.popdown()
            on_pick(emoji_copy)
        })
        grid.attach(btn, idx % 6, idx / 6, 1, 1)
    }

    pop.set_child(grid)
    attach_popover(pop, parent_btn)
    return pop
}

function _activity_summary(pres) {
    if (pres == null || !("activities" in pres) || typeof(pres.activities) != "array" || pres.activities.len() == 0) {
        return ""
    }
    local a = pres.activities[0]
    if (a == null) return ""
    local t = ("type" in a && a.type != null) ? a.type : 0
    if (t == 4 && "state" in a && a.state != null) return a.state
    local nm = ("name" in a && a.name != null) ? a.name : ""
    if (nm == "") return ""
    if (t == 0) return "Playing " + nm
    if (t == 1) return "Streaming " + nm
    if (t == 2) return "Listening to " + nm
    if (t == 3) return "Watching " + nm
    return nm
}

function open_user_profile_popover(parent_widget, user, member, gid, state, media, actions) {
    if (user == null || !("id" in user)) return
    local uid = user.id.tostring()
    local resolved_user = state.get_user(uid)
    if (resolved_user == null) resolved_user = user
    local resolved_member = member
    if (resolved_member == null && gid != null && gid in state.members && uid in state.members[gid]) {
        resolved_member = state.members[gid][uid]
    }
    local pres = state.get_presence(uid)

    local pop = Gtk.Popover.new()
    local box = Gtk.Box.new(Gtk.Orientation.vertical, 8)
    box.set_size_request(260, -1)
    box.set_margin_top(12)
    box.set_margin_bottom(12)
    box.set_margin_start(12)
    box.set_margin_end(12)

    local top = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
    top.append(make_avatar(media, resolved_user, 48, pres.status))

    local info = Gtk.Box.new(Gtk.Orientation.vertical, 2)
    info.set_hexpand(true)
    local dname = state.get_display_name(uid, gid)
    info.append(make_label(dname, "guild-title", true))
    local uname = ("username" in resolved_user && resolved_user.username != null) ? ("@" + resolved_user.username) : ""
    info.append(make_label(uname, "msg-time", true))
    if ("bot" in resolved_user && resolved_user.bot == true) {
        local btag = Gtk.Label.new("APP")
        btag.add_css_class("msg-bot-tag")
        btag.set_halign(Gtk.Align.start)
        info.append(btag)
    }
    top.append(info)
    box.append(top)

    local act = _activity_summary(pres)
    if (act != "") {
        local albl = make_label(act, "chat-header-topic", false)
        albl.set_wrap(true)
        box.append(albl)
    }

    // Roles
    if (resolved_member != null && "roles" in resolved_member && typeof(resolved_member.roles) == "array" && resolved_member.roles.len() > 0 && gid != null && gid in state.roles) {
        box.append(make_label("ROLES", "member-group-title"))
        local rwrap = Gtk.Box.new(Gtk.Orientation.vertical, 4)
        local rrow = null
        local shown = 0
        foreach (rid in resolved_member.roles) {
            local rk = rid.tostring()
            if (rk in state.roles[gid]) {
                if (shown % 3 == 0) {
                    rrow = Gtk.Box.new(Gtk.Orientation.horizontal, 4)
                    rwrap.append(rrow)
                }
                local r = state.roles[gid][rk]
                local rlbl = Gtk.Label.new("")
                rlbl.add_css_class("reaction-pill")
                local hex = ("color" in r && r.color != null && r.color != 0) ? format("#%06x", r.color) : null
                if (hex != null) {
                    rlbl.set_markup("<span foreground=\"" + hex + "\">● " + MD.escape_markup(r.name) + "</span>")
                } else {
                    rlbl.set_label("● " + r.name)
                }
                rrow.append(rlbl)
                shown++
            }
        }
        box.append(rwrap)
    }

    if (state.me == null || state.me.id.tostring() != uid) {
        local dm_btn = Gtk.Button.new_with_label("💬 Message " + dname)
        dm_btn.add_css_class("primary-btn")
        dm_btn.connect("clicked", function() {
            pop.popdown()
            actions.open_dm_with_user(uid)
        })
        box.append(dm_btn)
    }

    local copy_btn = Gtk.Button.new_with_label("Copy User ID")
    copy_btn.add_css_class("secondary-btn")
    copy_btn.connect("clicked", function() {
        pop.popdown()
        copy_to_clipboard(uid)
    })
    box.append(copy_btn)

    pop.set_child(box)
    attach_popover(pop, parent_widget)
    pop.popup()
}

return {
    QUICK_EMOJIS = QUICK_EMOJIS,
    render_batches = render_batches,
    weak_object = weak_object,
    clear_box = clear_box,
    preview_text = preview_text,
    attach_popover = attach_popover,
    open_uri = open_uri,
    copy_to_clipboard = copy_to_clipboard,
    make_status_dot = make_status_dot,
    make_avatar = make_avatar,
    make_label = make_label,
    make_emoji_popover = make_emoji_popover,
    open_user_profile_popover = open_user_profile_popover,
}
