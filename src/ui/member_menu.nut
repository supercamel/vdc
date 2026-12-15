local Gtk = import("Gtk", "4.0")
local GLib = import("GLib")
local W = import("widgets.nut")
local Members = import("../member_actions.nut")

function panel(spacing, margin) {
    local box = Gtk.Box.new(Gtk.Orientation.vertical, spacing)
    box.set_margin_start(margin)
    box.set_margin_end(margin)
    box.set_margin_top(margin)
    box.set_margin_bottom(margin)
    return box
}

function dialog(parent, title, name) {
    local win = Gtk.Window.new()
    win.set_title(title)
    win.set_modal(true)
    win.set_transient_for(parent)
    win.set_destroy_with_parent(true)
    win.set_default_size(380, -1)
    local box = panel(10, 18)
    box.append(W.make_label(name, "guild-title", true))
    win.set_child(box)
    return {win=win, box=box}
}

function confirm(parent, title, name, detail, label, run, initial = null, danger = false) {
    local d = dialog(parent, title, name)
    local description = W.make_label(detail)
    description.set_wrap(true)
    d.box.append(description)
    local entry = null
    if (initial != null) {
        entry = Gtk.Entry.new()
        entry.set_max_length(32)
        entry.set_placeholder_text("Server nickname")
        entry.set_text(initial)
        d.box.append(entry)
    }
    local error = W.make_label("", "error")
    error.set_wrap(true)
    error.set_visible(false)
    d.box.append(error)
    local bar = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    bar.set_halign(Gtk.Align.end)
    local cancel = Gtk.Button.new_with_label("Cancel")
    cancel.add_css_class("secondary-btn")
    cancel.connect("clicked", function() { d.win.close() })
    bar.append(cancel)
    local save = Gtk.Button.new_with_label(label)
    save.add_css_class(danger ? "danger-btn" : "primary-btn")
    local submit = function() {
        if (!bar.get_sensitive()) return
        bar.set_sensitive(false)
        if (entry != null) entry.set_sensitive(false)
        d.win.set_deletable(false)
        run(entry != null ? entry.get_text() : null, function(err) {
            d.win.set_deletable(true)
            if (err == null) { d.win.close(); return }
            bar.set_sensitive(true)
            if (entry != null) entry.set_sensitive(true)
            error.set_label(err)
            error.set_visible(true)
        })
    }
    save.connect("clicked", submit)
    if (entry != null) entry.connect("activate", submit)
    bar.append(save)
    d.box.append(bar)
    d.win.present()
    return d.win
}

function choices(d) {
    local scroll = Gtk.ScrolledWindow.new()
    scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
    scroll.set_min_content_height(260)
    scroll.set_vexpand(true)
    local list = panel(4, 2)
    scroll.set_child(list)
    d.box.append(scroll)
    local close = Gtk.Button.new_with_label("Close")
    close.add_css_class("secondary-btn")
    close.connect("clicked", function() { d.win.close() })
    d.box.append(close)
    return list
}

function option(list, text, label, clicked = null) {
    local row = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    local name = W.make_label(text, null, true)
    name.set_hexpand(true)
    name.set_tooltip_text(text)
    row.append(name)
    if (clicked != null) {
        local btn = Gtk.Button.new_with_label(label)
        btn.add_css_class("secondary-btn")
        btn.connect("clicked", clicked)
        row.append(btn)
    }
    list.append(row)
}

function roles(parent, state, actions, gid, uid) {
    local name = state.get_display_name(uid, gid)
    local d = dialog(parent, "Server Roles", name)
    local list = choices(d)
    local p = Members.permissions(state, gid, uid)
    local held = {}
    local ids = state.members.get(gid, {}).get(uid, {}).get("roles", null)
    if (typeof(ids) == "array") foreach (rid in ids) held[rid.tostring()] <- true
    local available = []
    if (gid in state.roles) foreach (rid, role in state.roles[gid]) {
        if (rid == gid) continue
        if (rid in held || Members.editable_role(p, gid, role)) available.append(role)
    }
    available.sort(function(a,b) {
        local order = (a.id.tostring() in held) <=> (b.id.tostring() in held)
        if (order != 0) return -order
        return b.get("position", 0) <=> a.get("position", 0)
    })
    list.append(W.make_label("ASSIGNED ROLES", "member-group-title"))
    if (!held.len()) list.append(W.make_label(ids == null ? "Roles unavailable" : "No additional roles"))
    foreach (rid, _ in held) if (!(gid in state.roles) || !(rid in state.roles[gid]))
        list.append(W.make_label("Role " + rid))
    local adding = false
    foreach (role in available) {
        local rid = role.id.tostring()
        local assigned = rid in held
        if (!assigned && !adding) {
            list.append(W.make_label("AVAILABLE ROLES", "member-group-title"))
            adding = true
        }
        local verb = assigned ? "Remove" : "Add"
        local role_name = role.name
        local action = function() {
            confirm(d.win, verb + " Role", name, verb + " the role “" + role_name + "”?", verb,
                function(_, done) {
                    actions.member_action(gid, uid, assigned ? "revoke" : "grant", rid, function(err) {
                        done(err)
                        if (err == null) d.win.close()
                    })
                })
        }
        option(list, role_name, verb, Members.editable_role(p, gid, role) ? action : null)
    }
    d.win.present()
    return d.win
}

function invite(parent, state, actions, gid, uid) {
    local d = dialog(parent, "Invite to Server", state.get_display_name(uid, gid))
    local detail = W.make_label("Send a single-use invite by direct message. It expires in 24 hours.")
    detail.set_wrap(true)
    d.box.append(detail)
    local list = choices(d)
    local error = W.make_label("", "error")
    error.set_wrap(true)
    d.box.append(error)
    foreach (id in state.guild_order) {
        if (id == gid || !(id in state.guilds) || Members.invite_channel(state, id, uid) == null) continue
        local destination = id
        option(list, state.guilds[id].name, "Send Invite", function() {
            list.set_sensitive(false)
            actions.member_action(gid, uid, "invite", destination, function(err) {
                if (err == null) { d.win.close(); return }
                error.set_label(err)
                list.set_sensitive(true)
            })
        })
    }
    if (list.get_first_child() == null) {
        local empty = W.make_label("No other servers available where you can create an invite.")
        empty.set_wrap(true)
        list.append(empty)
    }
    d.win.present()
    return d.win
}

function open(anchor, state, media, actions, gid, uid, dm_cid = null) {
    local dm = dm_cid != null
    if (state.me == null || (!dm && !(gid in state.guilds))) return null
    local parent = anchor.get_root()
    local mine = uid == state.me.id.tostring()
    local user = mine ? state.me : state.get_user(uid)
    local member = dm ? null : state.members.get(gid, {}).get(uid, null)
    if (!dm && member == null && !mine) return null
    if (member == null) member = {}
    local name = state.get_display_name(uid, gid)
    local account = state.config.get("auth_type", "user") != "bot"
    local bot = user != null && user.get("bot", false)
    local rel = state.relationships.get(uid, {})
    local kind = rel.get("type", 0)
    local ignored = rel.get("user_ignored", false)
    local p = dm ? null : Members.permissions(state, gid, uid)
    local pop = Gtk.Popover.new()
    pop.set_position(dm ? Gtk.PositionType.right : Gtk.PositionType.left)
    pop.set_has_arrow(false)
    local box = panel(0, 5)
    box.set_size_request(208, -1)
    local item = function(label, fn, danger = false) {
        local btn = Gtk.Button.new()
        btn.add_css_class("channel-row")
        if (danger) btn.add_css_class("member-danger")
        btn.set_child(W.make_label(label))
        btn.connect("clicked", function() {
            pop.popdown()
            fn()
        })
        box.append(btn)
    }
    local line = function() { box.append(Gtk.Separator.new(Gtk.Orientation.horizontal)) }
    local ask = function(title, label, detail, op, value = null) {
        return confirm(parent, title, name, detail, label, function(_, done) {
            actions.member_action(gid, uid, op, value, done)
        }, null, true)
    }
    item("Profile", function() { W.open_user_profile_popover(anchor, user, member, gid, state, media, actions) })
    if (dm) item("Message", function() { actions.open_channel(dm_cid) })
    else if (!mine && kind != 2) item("Message", function() { actions.open_dm_with_user(uid) })
    if (!mine && kind != 2 && account && !bot) {
        item("Start Voice Call", function() { actions.member_action(gid, uid, "call") })
    }
    if (!dm) line()
    if (!dm && p.nick) item(mine ? "Change My Nickname" : "Change Nickname", function() {
        local nick = member.get("nick", null)
        confirm(parent, "Server Nickname", name, "Leave blank to reset the nickname on this server.", "Save",
            function(text, done) { actions.member_action(gid, uid, "nick", text, done) }, nick == null ? "" : nick)
    })
    if (!dm) item("Server Roles", function() { roles(parent, state, actions, gid, uid) })
    if (!mine && account) {
        line()
        if (!bot && kind != 2) {
            item("Invite to Server", function() { invite(parent, state, actions, gid, uid) })
            if (kind == 0 || kind == 3) item(kind == 3 ? "Accept Friend Request" : "Add Friend",
                function() { actions.member_action(gid, uid, "friend") })
            else if (kind == 4) box.append(W.make_label("Friend request sent", "member-group-title"))
        }
        if (kind != 2) item(ignored ? "Unignore" : "Ignore", function() {
            actions.member_action(gid, uid, ignored ? "unignore" : "ignore")
        })
        if (kind == 2) item("Unblock", function() { actions.member_action(gid, uid, "unblock") })
        else item("Block", function() {
            ask("Block User", "Block", "Block this user across Discord? This also removes them as a friend.", "block")
        }, true)
    }
    if (!dm && (p.timeout || p.kick || p.ban)) line()
    local server = dm ? "" : state.guilds[gid].name
    if (!dm && p.timeout) {
        local until = member.get("communication_disabled_until", null)
        local expires = until != null ? GLib.DateTime.new_from_iso8601(until, null) : null
        local active = expires != null && expires.to_unix() > GLib.DateTime.new_now_utc().to_unix()
        local label = active ? "Remove Timeout" : "Time Out"
        item(label, function() {
            ask(label, label, active ? "End this member’s timeout in " + server + "?" :
                "Time out this member in " + server + " for 10 minutes?", "timeout", !active)
        }, !active)
    }
    if (!dm && p.kick) item("Kick", function() { ask("Kick Member", "Kick", "Remove this member from " + server + "? They can rejoin with an invite.", "kick") }, true)
    if (!dm && p.ban) item("Ban", function() { ask("Ban Member", "Ban", "Ban this member from " + server + "? Their message history will be kept.", "ban") }, true)
    line()
    item("Copy User ID", function() { W.copy_to_clipboard(uid) })
    local scroll = Gtk.ScrolledWindow.new()
    scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
    scroll.set_propagate_natural_height(true)
    scroll.set_max_content_height(480)
    scroll.set_child(box)
    pop.set_child(scroll)
    W.attach_popover(pop, anchor)
    pop.popup()
    return pop
}

return {open=open, roles=roles, invite=invite, confirm=confirm, dialog=dialog}
