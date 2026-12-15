local Gtk = import("Gtk", "4.0")
local W = import("widgets.nut")
local Menu = import("member_menu.nut")
local Settings = import("../server_settings.nut")

function preferences(parent, actions, gid, name, op) {
    local privacy = op == "privacy"
    local d = Menu.dialog(parent, privacy ? "Privacy Settings" : "Edit Per-server Profile", name)
    local status = W.make_label("Loading…")
    status.set_wrap(true)
    d.box.append(status)
    d.win.present()
    actions.server_action(gid, op, null, function(err, data) {
        if (!d.win.get_visible()) return
        if (err != null) { status.set_label(err); return }
        local inputs = {}, allow = null
        if (privacy) {
            status.set_label("Allow direct messages from members of this server.")
            allow = Gtk.CheckButton.new_with_label("Direct Messages")
            allow.set_active(data)
            d.box.append(allow)
        } else {
            status.set_label("Clear a field to use your global profile.")
            local field = function(key, title, limit) {
                d.box.append(W.make_label(title))
                local entry = Gtk.Entry.new()
                entry.set_max_length(limit)
                if (data[key] != null) entry.set_text(data[key])
                inputs[key] <- entry
                d.box.append(entry)
            }
            field("nick", "Server Nickname", 32)
            inputs.nick.set_sensitive(data.can_nick)
            field("pronouns", "Pronouns", 40)
            field("bio", "About Me (Nitro)", 190)
        }
        local save = Gtk.Button.new_with_label("Save Changes")
        save.add_css_class("primary-btn")
        save.connect("clicked", function() {
            local patch = {}
            foreach (key, entry in inputs) {
                local text = entry.get_text()
                if (text != (data[key] == null ? "" : data[key])) patch[key] <- text == "" ? null : text
            }
            d.box.set_sensitive(false)
            d.win.set_deletable(false)
            actions.server_action(gid, op, privacy ? allow.get_active() : patch, function(error, _) {
                d.win.set_deletable(true)
                if (error == null) { d.win.close(); return }
                d.box.set_sensitive(true)
                status.set_label(error)
                status.add_css_class("error")
            })
        })
        d.box.append(save)
    })
    return d.win
}

function open(anchor, state, actions, gid) {
    local parent = anchor.get_root()
    local server = state.guilds[gid]
    local name = server.get("name", "Server")
    local user = state.config.get("auth_type", "user") != "bot"
    local prefs = state.guild_settings.get(gid, {})
    local pop = Gtk.Popover.new()
    pop.set_position(state.config.get("layout", "official") == "vdc" ? Gtk.PositionType.bottom : Gtk.PositionType.right)
    pop.set_has_arrow(false)
    local scroll = Gtk.ScrolledWindow.new()
    scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
    scroll.set_propagate_natural_height(true)
    scroll.set_max_content_height(568)
    scroll.set_size_request(194, -1)
    pop.set_child(scroll)
    local box = null, main = null
    local separator = function() {
        local line = Gtk.Separator.new(Gtk.Orientation.horizontal)
        line.set_margin_top(7)
        line.set_margin_bottom(7)
        box.append(line)
    }
    local item = function(label, activate, check = null, more = false, sub = null) {
        local btn = Gtk.Button.new()
        btn.add_css_class("flat")
        btn.add_css_class("server-option")
        local row = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        local labels = Gtk.Box.new(Gtk.Orientation.vertical, 1)
        labels.set_hexpand(true)
        labels.append(W.make_label(label, null, true))
        if (sub != null) labels.append(W.make_label(sub, "msg-time", true))
        row.append(labels)
        if (more) row.append(Gtk.Image.new_from_icon_name("go-next-symbolic"))
        if (check != null) {
            local tick = Gtk.CheckButton.new()
            tick.set_active(check)
            tick.set_can_target(false)
            tick.set_focusable(false)
            row.append(tick)
        }
        btn.set_child(row)
        btn.connect("clicked", function() {
            if (!more) pop.popdown()
            if (state.guilds.get(gid, null) == server) activate()
        })
        box.append(btn)
        return btn
    }
    local page = function(title = null) {
        box = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        scroll.set_child(box)
        if (title != null) {
            item("‹  " + title, main, null, true)
            separator()
        }
    }
    local change = function(patch) { actions.server_action(gid, "settings", patch) }
    local confirm = function(label, text, button, op, danger = false) {
        Menu.confirm(parent, label, name, text, button, function(_, done) {
            actions.server_action(gid, op, null, function(err, result) { done(err) })
        }, null, danger)
    }
    local mute = function() {
        page("Mute Server")
        foreach (duration in [["For 15 Minutes",900], ["For 1 Hour",3600], ["For 3 Hours",10800],
                              ["For 8 Hours",28800], ["For 24 Hours",86400], ["Until I turn it back on",-1]]) {
            local seconds = duration[1]
            item(duration[0], function() { change(Settings.mute_patch(seconds)) })
        }
    }
    local notifications = function() {
        page("Notification Settings")
        foreach (i, label in Settings.levels) {
            local level = i
            item(label, function() { change({message_notifications=level}) }, level == Settings.level(state, gid))
        }
    }
    local move = function() {
        page("Move to...")
        local target = box
        local status = W.make_label("Loading folders…", "msg-time")
        box.append(status)
        actions.server_action(gid, "move", null, function(err, folders) {
            if (!pop.get_visible() || box != target) return
            if (err != null) { status.set_wrap(true); status.set_label(err); return }
            box.remove(status)
            local place = function(id, label) {
                item(label, function() { actions.server_action(gid, "move", id) })
            }
            place("top", "Top of Server List")
            place("bottom", "Bottom of Server List")
            local index = 0
            foreach (folder in folders) {
                if (folder.get("id", null) == null || folder.guild_ids.find(gid) != null) continue
                if (++index == 1) separator()
                local title = folder.get("name", null)
                place(folder.id.tostring(), title ? title : "Folder " + index)
            }
        })
    }
    local copy = function() {
        page("Copy Server Info")
        item("Copy Server ID", function() { W.copy_to_clipboard(gid) })
        item("Copy Server Name", function() { W.copy_to_clipboard(name) })
        item("Copy Server Link", function() { W.copy_to_clipboard("https://discord.com/channels/" + gid) })
    }
    main = function() {
        page()
        item("Mark As Read", function() { actions.mark_guild_read(gid) })
        separator()
        item("Invite to Server", function() {
            confirm("Invite to Server", "Create a single-use invite link that expires in 24 hours?", "Create & Copy Link", "invite")
        })
        if (state.can_manage_guild(gid)) item("Server Settings", function() { actions.open_edit_guild(gid) })
        if (user) {
            separator()
            if (Settings.muted(prefs)) item("Unmute Server", function() { change(Settings.mute_patch(0)) })
            else item("Mute Server", mute, null, true)
            item("Notification Settings", notifications, null, true, Settings.levels[Settings.level(state, gid)])
            local hide = prefs.get("hide_muted_channels", false)
            item("Hide Muted Channels", function() { change({hide_muted_channels=!hide}) }, hide)
            item("Show All Channels", function() { change(Settings.toggle_all(prefs)) }, Settings.show_all(prefs))
            separator()
            item("Privacy Settings", function() { preferences(parent, actions, gid, name, "privacy") })
            item("Edit Per-server Profile", function() { preferences(parent, actions, gid, name, "profile") })
            separator()
            item("Move to...", move, null, true)
        }
        separator()
        item("Report Server", function() {
            Menu.confirm(parent, "Report Server", name, "Copy the server ID and open Discord’s reporting instructions in your browser. You’ll submit the report yourself.",
                "Copy ID & Open Guide", function(_, done) {
                    W.copy_to_clipboard(gid)
                    W.open_uri("https://discord.com/safety/360044103651-reporting-abusive-behavior-to-discord")
                    done(null)
                })
        })
        if (!state.owns_guild(gid)) {
            item("Leave Server", function() {
                confirm("Leave Server", "Leave this server? You may need another invitation to rejoin.", "Leave Server", "leave", true)
            }).add_css_class("server-danger")
        }
        separator()
        item("Copy Server Info", copy, null, true)
    }
    main()
    W.attach_popover(pop, anchor)
    pop.popup()
    return pop
}

return {open=open, preferences=preferences}
