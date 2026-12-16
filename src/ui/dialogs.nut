// src/ui/dialogs.nut — Settings Dialog and Quick Switcher (Ctrl+K)

local GLib  = import("GLib")
local Gtk   = import("Gtk", "4.0")
local Gdk   = import("Gdk", "4.0")
local DeleteServer = import("delete_server.nut")
local ServerIcon = import("server_icon.nut")
local W     = import("widgets.nut")
local Theme = import("../theme.nut")
local Background = import("background.nut")

function open_settings_dialog(parent_win, state, actions) {
    local win = Gtk.Window.new()
    win.set_title("VDC Settings")
    win.set_default_size(520, 480)
    win.set_modal(true)
    if (parent_win != null) win.set_transient_for(parent_win)

    local box = Gtk.Box.new(Gtk.Orientation.vertical, 14)
    box.set_margin_top(20)
    box.set_margin_bottom(20)
    box.set_margin_start(24)
    box.set_margin_end(24)

    box.append(W.make_label("Connection & Account", "guild-title"))

    local ping_str = state.gateway_ping >= 0 ? (state.gateway_ping + " ms") : "—"
    local uname = (state.me != null) ? state.get_display_name(state.me.id) : "Not connected"
    local status_lbl = W.make_label(
        format("Status: %s  |  User: %s  |  Gateway Ping: %s", state.mode.toupper(), uname, ping_str),
        "chat-header-topic"
    )
    box.append(status_lbl)

    local acc_row = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    local switch_btn = Gtk.Button.new_with_label("Switch Account")
    switch_btn.add_css_class("primary-btn")
    switch_btn.connect("clicked", function() {
        win.close()
        actions.open_login()
    })
    acc_row.append(switch_btn)

    local logout_btn = Gtk.Button.new_with_label("Log Out")
    logout_btn.add_css_class("danger-btn")
    logout_btn.connect("clicked", function() {
        win.close()
        actions.logout()
    })
    acc_row.append(logout_btn)
    box.append(acc_row)

    box.append(W.make_label("Layout", "guild-title"))
    local modes = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    modes.add_css_class("layout-options")
    modes.set_homogeneous(true)
    local official = Gtk.ToggleButton.new_with_label("Official layout")
    local custom = Gtk.ToggleButton.new_with_label("VDC layout")
    custom.set_group(official)
    local detail = W.make_label("", "chat-header-topic")
    detail.set_wrap(true)
    detail.set_max_width_chars(52)
    local describe = function() {
        detail.set_label(custom.get_active() ?
            "Servers across the top, a shared inbox and conversation history." :
            "Servers on the left, channels beside chat and members on the right.")
    }
    if (state.config.get("layout", "official") == "vdc") custom.set_active(true)
    else official.set_active(true)
    describe()
    foreach (button in [official, custom]) {
        local b = button
        b.connect("toggled", function() {
            if (!b.get_active()) return
            actions.set_layout(custom.get_active() ? "vdc" : "official")
            describe()
        })
        modes.append(b)
    }
    box.append(modes)
    box.append(detail)
    box.append(W.make_label("Appearance", "guild-title"))

    local theme_flow = Gtk.FlowBox.new()
    theme_flow.set_selection_mode(Gtk.SelectionMode.none)
    theme_flow.set_column_spacing(6)
    theme_flow.set_row_spacing(6)
    theme_flow.set_max_children_per_line(4)
    foreach (t in Theme.THEMES) {
        local b = Gtk.Button.new_with_label(t.label)
        local is_cur = (state.config.theme == t.id)
        b.add_css_class(is_cur ? "primary-btn" : "secondary-btn")
        local tid = t.id
        b.connect("clicked", function() {
            actions.set_theme(tid)
            win.close()
            open_settings_dialog(parent_win, state, actions)
        })
        theme_flow.append(b)
    }
    box.append(theme_flow)
    box.append(Background.settings(win, state, actions))

    local compact_chk = Gtk.CheckButton.new_with_label("Compact message avatars")
    compact_chk.set_active(state.config.compact_mode)
    compact_chk.connect("toggled", function() {
        actions.set_compact_mode(compact_chk.get_active())
    })
    box.append(compact_chk)

    local notif_chk = Gtk.CheckButton.new_with_label("Desktop notifications for DMs and server activity")
    notif_chk.set_active(state.config.notifications)
    notif_chk.connect("toggled", function() {
        actions.set_notifications(notif_chk.get_active())
    })
    box.append(notif_chk)
    local tray = Gtk.CheckButton.new_with_label("Close to tray and keep calls running")
    tray.set_active(state.config.close_to_tray)
    tray.connect("toggled", function() { actions.set_close_to_tray(tray.get_active()) })
    box.append(tray)
    local mic = Gtk.Button.new_with_label("Microphone & Voice Diagnostics")
    mic.connect("clicked", function() { actions.open_audio(win) })
    box.append(mic)

    // Local Storage (SQLite via sqsql)
    if (state.storage != null) {
        box.append(W.make_label("Local Storage (SQLite via sqsql)", "guild-title"))
        local st = state.storage.get_stats()
        local st_lbl = W.make_label(
            format("SQLite %s  |  %d messages  |  %d drafts\n%s",
                st.sqlite_version, st.messages, st.drafts, st.path),
            "chat-header-topic"
        )
        st_lbl.set_wrap(true)
        box.append(st_lbl)

        local clear_btn = Gtk.Button.new_with_label("Clear Cached Messages")
        clear_btn.add_css_class("secondary-btn")
        clear_btn.set_halign(Gtk.Align.start)
        clear_btn.connect("clicked", function() {
            actions.clear_local_cache()
            win.close()
            open_settings_dialog(parent_win, state, actions)
        })
        box.append(clear_btn)
    }

    // Shortcuts legend
    box.append(W.make_label("Keyboard Shortcuts", "guild-title"))
    local shortcuts = W.make_label(
        "Ctrl+K  — Quick Switcher (jump to any channel or DM)\n" +
        "Ctrl+F  — Toggle Message Search\n" +
        "Ctrl+,  — Open Settings\n" +
        "Ctrl+Shift+L  — Switch layouts\n" +
        "Ctrl+I  — Inbox in VDC layout\n" +
        "Alt+Left / Right  — Conversation history in VDC layout\n" +
        "Up Arrow (empty input)  — Edit your last message\n" +
        "Escape  — Cancel Reply / Edit",
        "chat-header-topic"
    )
    shortcuts.set_wrap(true)
    box.append(shortcuts)

    local close_btn = Gtk.Button.new_with_label("Done")
    close_btn.add_css_class("secondary-btn")
    close_btn.set_halign(Gtk.Align.end)
    close_btn.connect("clicked", function() { win.close() })
    box.append(close_btn)

    local scroll = Gtk.ScrolledWindow.new()
    scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
    scroll.set_propagate_natural_height(true)
    scroll.set_max_content_height(690)
    scroll.set_child(box)
    win.set_child(scroll)
    win.present()
    return win
}

function open_quick_switcher(parent_win, state, actions) {
    local win = Gtk.Window.new()
    win.set_title("Quick Switcher")
    win.set_default_size(480, 400)
    win.set_modal(true)
    if (parent_win != null) win.set_transient_for(parent_win)

    local box = Gtk.Box.new(Gtk.Orientation.vertical, 10)
    box.set_margin_top(16)
    box.set_margin_bottom(16)
    box.set_margin_start(16)
    box.set_margin_end(16)

    local entry = Gtk.SearchEntry.new()
    entry.set_placeholder_text("Where would you like to go? (#channel, @dm, server...)")
    box.append(entry)

    local scroll = Gtk.ScrolledWindow.new()
    scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
    scroll.set_vexpand(true)

    local list_box = Gtk.Box.new(Gtk.Orientation.vertical, 4)
    scroll.set_child(list_box)
    box.append(scroll)

    // Collect searchable entries
    local entries = []
    foreach (cid in state.get_sorted_dm_channels()) {
        if (cid in state.channels) {
            local ch = state.channels[cid]
            local label = "@" + state.get_channel_display_name(ch)
            entries.append({ label = label, sub = "Direct Message", guild_id = null, channel_id = cid })
        }
    }
    foreach (gid in state.guild_order) {
        local gname = (gid in state.guilds && "name" in state.guilds[gid]) ? state.guilds[gid].name : "Server"
        if (gid in state.guild_channels) {
            foreach (cid in state.guild_channels[gid]) {
                if (cid in state.channels) {
                    local ch = state.channels[cid]
                    local ctype = ("type" in ch && ch.type != null) ? ch.type : 0
                    if (ctype == 4 || ctype == 2 || ctype == 13) continue
                    if (!state.can_view_channel(ch, gid)) continue
                    local label = "#" + state.get_channel_display_name(ch)
                    entries.append({ label = label, sub = gname, guild_id = gid, channel_id = cid })
                }
            }
        }
    }

    local first_match = null
    local rebuild = function(q) {
        W.clear_box(list_box)
        first_match = null
        local ql = q != null ? q.tolower() : ""
        local count = 0
        foreach (item in entries) {
            if (ql == "" || item.label.tolower().find(ql) != null || item.sub.tolower().find(ql) != null) {
                if (first_match == null) first_match = item
                local btn = Gtk.Button.new()
                btn.add_css_class("channel-row")
                local hbox = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
                local l1 = W.make_label(item.label, "user-panel-name", true)
                l1.set_hexpand(true)
                hbox.append(l1)
                hbox.append(W.make_label(item.sub, "msg-time", true))
                btn.set_child(hbox)
                local it = item
                btn.connect("clicked", function() {
                    win.close()
                    actions.jump_to(it.guild_id, it.channel_id)
                })
                list_box.append(btn)
                count++
                if (count >= 25) break
            }
        }
    }

    entry.connect("search-changed", function() {
        rebuild(entry.get_text())
    })
    entry.connect("activate", function() {
        if (first_match != null) {
            local it = first_match
            win.close()
            actions.jump_to(it.guild_id, it.channel_id)
        }
    })

    local key_ctrl = Gtk.EventControllerKey.new()
    key_ctrl.connect("key-pressed", function(keyval, keycode, mods) {
        if (keyval == Gdk.KEY_Escape) {
            win.close()
            return true
        }
        return false
    })
    win.add_controller(key_ctrl)

    rebuild("")
    win.set_child(box)
    win.present()
    entry.grab_focus()
}

function open_edit_guild_dialog(parent_win, guild, actions, media, pick_icon = null) {
    if (guild == null || !("id" in guild)) return
    local gid = guild.id.tostring()

    local win = Gtk.Window.new()
    win.set_title("Server Settings — " + (("name" in guild && guild.name != null) ? guild.name : "Server"))
    win.set_default_size(460, -1)
    win.set_modal(true)
    if (parent_win != null) {
        win.set_transient_for(parent_win)
        win.set_destroy_with_parent(true)
    }

    local box = Gtk.Box.new(Gtk.Orientation.vertical, 8)
    box.set_margin_top(16)
    box.set_margin_bottom(20)
    box.set_margin_start(24)
    box.set_margin_end(24)

    // Compare against what was displayed at open time, even after gateway updates.
    local original = clone guild
    local name = ("name" in original && original.name != null) ? original.name : ""
    local description = ("description" in original && original.description != null) ? original.description : ""
    box.append(W.make_label("Server Name", "member-group-title"))
    local name_entry = Gtk.Entry.new()
    name_entry.set_text(name)
    box.append(name_entry)
    box.append(W.make_label("Server Icon", "member-group-title"))
    local icon = ServerIcon.editor(win, original, media, pick_icon != null ? pick_icon : ServerIcon.choose)
    box.append(icon.widget)

    box.append(W.make_label("Description", "member-group-title"))
    local desc_scroll = Gtk.ScrolledWindow.new()
    desc_scroll.set_min_content_height(84)
    desc_scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
    local desc = Gtk.TextView.new()
    desc.set_wrap_mode(Gtk.WrapMode.word_char)
    desc.set_accepts_tab(false)
    desc.set_left_margin(8)
    desc.set_right_margin(8)
    desc.set_top_margin(6)
    desc.set_bottom_margin(6)
    local buffer = desc.get_buffer()
    buffer.set_text(description, -1)
    desc_scroll.set_child(desc)
    box.append(desc_scroll)

    local selectors = {}
    local add_choice = function(key, label, options) {
        if (!(key in original) || original[key] == null || original[key] < 0 || original[key] >= options.len()) return
        box.append(W.make_label(label, "member-group-title"))
        local choice = Gtk.DropDown.new_from_strings(options)
        choice.set_selected(original[key])
        selectors[key] <- choice
        box.append(choice)
    }
    add_choice("default_message_notifications", "Default Notifications", ["All messages", "Only mentions"])
    add_choice("verification_level", "Verification Level", ["None", "Low", "Medium", "High", "Highest"])

    local error = W.make_label("", "error")
    error.set_wrap(true)
    error.set_max_width_chars(48)
    error.set_visible(false)
    box.append(error)
    local show_error = function(message) {
        error.set_label(message)
        error.set_visible(true)
    }

    local btn_row = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    btn_row.set_margin_top(12)
    btn_row.set_halign(Gtk.Align.end)
    local cancel_btn = Gtk.Button.new_with_label("Cancel")
    cancel_btn.add_css_class("secondary-btn")
    cancel_btn.connect("clicked", function() { win.close() })
    if (name != "" && actions.owns_guild(gid)) {
        local remove = Gtk.Button.new_with_label("Delete Server…")
        remove.add_css_class("danger-btn")
        remove.connect("clicked", function() { DeleteServer.open(win, guild, name, actions) })
        btn_row.append(remove)
    }
    btn_row.append(cancel_btn)

    local save_btn = Gtk.Button.new_with_label("Save Changes")
    save_btn.add_css_class("primary-btn")
    local saving = false
    win.connect("close-request", function() { return saving })
    save_btn.connect("clicked", function() {
        if (saving) return
        if (icon.busy) { show_error("Wait for the icon preview to finish loading."); return }
        local new_name = strip(name_entry.get_text())
        local length = GLib.utf8_strlen(new_name, -1)
        if (length < 2 || length > 100) {
            show_error("Use 2 to 100 characters for the server name.")
            return
        }
        local patch = {}
        if (icon.changed) patch["icon"] <- icon.value
        if (new_name != name) patch["name"] <- new_name
        local new_desc = buffer.get_text(buffer.get_start_iter(), buffer.get_end_iter(), false)
        if (new_desc != description) patch["description"] <- strip(new_desc) == "" ? null : new_desc
        foreach (key, choice in selectors) {
            local value = choice.get_selected()
            if (value != original[key]) patch[key] <- value
        }
        if (patch.len() == 0) {
            win.close()
            return
        }
        saving = true
        error.set_visible(false)
        // Let the active text input finish editing before disabling its parent.
        win.set_focus(null)
        box.set_sensitive(false)
        save_btn.set_label("Saving…")
        actions.edit_guild(gid, patch, function(reason) {
            saving = false
            if (reason == null) {
                win.close()
                return
            }
            box.set_sensitive(true)
            save_btn.set_label("Save Changes")
            show_error("Could not save changes. " + reason)
        })
    })
    btn_row.append(save_btn)
    box.append(btn_row)
    win.set_child(box)
    win.present()
    return win
}

function channel_form(parent_win, title) {
    local win = Gtk.Window.new()
    win.set_title(title)
    win.set_default_size(460, -1)
    win.set_modal(true)
    if (parent_win != null) {
        win.set_transient_for(parent_win)
        win.set_destroy_with_parent(true)
    }
    local box = Gtk.Box.new(Gtk.Orientation.vertical, 8)
    box.set_margin_top(16)
    box.set_margin_bottom(20)
    box.set_margin_start(24)
    box.set_margin_end(24)
    win.set_child(box)
    return {win = win, box = box}
}

// Preserve the current parent even if it is no longer an available destination.
// The ID list also disambiguates duplicate category names.
function category_picker(box, state, gid, selected, ch = null) {
    local ids = [], labels = []
    if (selected == null || state.can_place_channel(gid, null)) {
        ids.append(null)
        labels.append("No Category")
    }
    foreach (cat in state.channel_categories(gid)) {
        local id = cat.id.tostring()
        if (!state.can_place_channel(gid, id)) continue
        ids.append(id)
        labels.append(("name" in cat && cat.name != null) ? cat.name : "Category")
    }
    if (ids.find(selected) == null) {
        ids.append(selected)
        labels.append("Current category (unavailable)")
    }
    box.append(W.make_label("Category", "member-group-title"))
    local choice = Gtk.DropDown.new_from_strings(labels)
    choice.set_selected(ids.find(selected))
    choice.set_sensitive(ids.len() > 1)
    box.append(choice)
    local value = function() { return ids[choice.get_selected()] }
    local sync = null
    if (ch != null) {
        sync = Gtk.CheckButton.new_with_label("Sync permissions with category")
        local original = ("parent_id" in ch && ch.parent_id != null) ? ch.parent_id.tostring() : null
        local hint = W.make_label("", "chat-header-topic")
        hint.set_wrap(true)
        hint.set_max_width_chars(46)
        box.append(sync)
        box.append(hint)
        local update = function() {
            local id = value()
            local moving = id != null && id != original
            local can_sync = moving && state.can_sync_category(ch, id)
            sync.set_active(false)
            sync.set_visible(can_sync)
            hint.set_visible(moving)
            hint.set_label(can_sync ? "Syncing replaces this channel’s permission overrides and may change who can see it." :
                "This channel will keep its existing permissions.")
        }
        choice.connect("notify::selected", function(_) { update() })
        update()
    }
    return {value = value, sync = function() { return sync != null && sync.get_active() }}
}

function finish_channel_form(form, actions, gid, cid, submit_label, fields, picker, entry, allow_delete) {
    local win = form.win, box = form.box
    local error = W.make_label("", "error")
    error.set_wrap(true)
    error.set_max_width_chars(48)
    error.set_visible(false)
    box.append(error)
    local row = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    row.set_margin_top(14)
    if (allow_delete) {
        local armed = false
        local del = Gtk.Button.new_with_label("Delete Channel")
        del.add_css_class("danger-btn")
        del.connect("clicked", function() {
            if (!armed) {
                armed = true
                del.set_label("Confirm Delete?")
                return
            }
            win.close()
            actions.delete_channel(cid)
        })
        row.append(del)
    }
    local spacer = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
    spacer.set_hexpand(true)
    row.append(spacer)
    local cancel = Gtk.Button.new_with_label("Cancel")
    cancel.add_css_class("secondary-btn")
    cancel.connect("clicked", function() { win.close() })
    row.append(cancel)

    local save = Gtk.Button.new_with_label(submit_label)
    save.add_css_class("primary-btn")
    local saving = false
    win.connect("close-request", function() { return saving })
    local submit = function() {
        if (saving) return
        if (entry != null && strip(entry.get_text()) == "") {
            error.set_label("Enter a name before saving.")
            error.set_visible(true)
            return
        }
        local payload = fields()
        if (payload.len() == 0) {
            win.close()
            return
        }
        saving = true
        error.set_visible(false)
        win.set_focus(null)
        box.set_sensitive(false)
        save.set_label("Saving…")
        actions.save_channel(gid, cid, payload, picker != null && picker.sync(), function(reason) {
            saving = false
            if (reason == null) {
                win.close()
                return
            }
            box.set_sensitive(true)
            save.set_label(submit_label)
            error.set_label("Could not save changes. " + reason)
            error.set_visible(true)
        })
    }
    save.connect("clicked", submit)
    if (entry != null) entry.connect("activate", submit)
    row.append(save)
    box.append(row)
    win.present()
    if (entry != null) entry.grab_focus()
    return win
}

function open_create_channel_dialog(parent_win, gid, state, actions, parent_id = null, category = false) {
    local title = category ? "Create Category" : "Create Channel"
    local form = channel_form(parent_win, title)
    local box = form.box
    local voice = null, picker = null, topic = null
    if (!category) {
        box.append(W.make_label("Channel Type", "member-group-title"))
        local types = Gtk.Box.new(Gtk.Orientation.horizontal, 20)
        local text = Gtk.CheckButton.new_with_label("#  Text")
        voice = Gtk.CheckButton.new_with_label("🔊  Voice")
        voice.set_group(text)
        text.set_active(true)
        types.append(text)
        types.append(voice)
        box.append(types)
        picker = category_picker(box, state, gid, parent_id)
    }

    box.append(W.make_label(category ? "Category Name" : "Channel Name", "member-group-title"))
    local name = Gtk.Entry.new()
    name.set_max_length(100)
    name.set_placeholder_text(category ? "New Category" : "new-channel")
    box.append(name)
    if (!category) {
        local topic_label = W.make_label("Topic (optional)", "member-group-title")
        topic = Gtk.Entry.new()
        topic.set_placeholder_text("Channel topic...")
        box.append(topic_label)
        box.append(topic)
        voice.connect("toggled", function() {
            topic_label.set_visible(!voice.get_active())
            topic.set_visible(!voice.get_active())
            name.set_placeholder_text(voice.get_active() ? "Voice Lounge" : "new-channel")
        })
    }
    local fields = function() {
        local kind = category ? 4 : (voice.get_active() ? 2 : 0)
        local payload = {name = strip(name.get_text()), type = kind}
        if (picker != null && picker.value() != null) payload["parent_id"] <- picker.value()
        if (kind == 0 && strip(topic.get_text()) != "") payload["topic"] <- strip(topic.get_text())
        return payload
    }
    return finish_channel_form(form, actions, gid, null, title, fields, picker, name, false)
}

function open_edit_channel_dialog(parent_win, ch, state, actions, destination = null) {
    local cid = ch.id.tostring(), gid = ch.guild_id.tostring()
    local ctype = ("type" in ch) ? ch.type : 0
    local moving = destination != null
    local category = ctype == 4
    local title = moving ? "Move Channel" : (category ? "Edit Category" : "Edit Channel")
    local original_name = ("name" in ch && ch.name != null) ? ch.name : ""
    local parent_id = ("parent_id" in ch && ch.parent_id != null) ? ch.parent_id.tostring() : null
    local form = channel_form(parent_win, title + " — " + original_name)
    local box = form.box
    local name = null, picker = null
    if (!moving) {
        box.append(W.make_label(category ? "Category Name" : "Channel Name", "member-group-title"))
        name = Gtk.Entry.new()
        name.set_max_length(100)
        name.set_text(original_name)
        box.append(name)
    }
    if (state.can_categorize(ch)) {
        picker = category_picker(box, state, gid, moving ? destination : parent_id, ch)
    }

    local topic = null, slow = null, nsfw = null
    local original_topic = ("topic" in ch && ch.topic != null) ? ch.topic : ""
    local original_slow = ("rate_limit_per_user" in ch && ch.rate_limit_per_user != null) ? ch.rate_limit_per_user : 0
    local original_nsfw = "nsfw" in ch && ch.nsfw == true
    if (!moving && (ctype == 0 || ctype == 5 || ctype == 15)) {
        box.append(W.make_label("Channel Topic", "member-group-title"))
        topic = Gtk.Entry.new()
        topic.set_placeholder_text("Let everyone know how to use this channel...")
        topic.set_text(original_topic)
        box.append(topic)
        local row = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
        local label = W.make_label("Slowmode (seconds)", "member-group-title")
        label.set_hexpand(true)
        row.append(label)
        slow = Gtk.SpinButton.new_with_range(0, 21600, 1)
        slow.set_value(original_slow)
        row.append(slow)
        box.append(row)
        nsfw = Gtk.CheckButton.new_with_label("Age-Restricted Channel (NSFW)")
        nsfw.set_active(original_nsfw)
        box.append(nsfw)
    }
    local fields = function() {
        local patch = {}
        if (name != null && name.get_text() != original_name) patch["name"] <- strip(name.get_text())
        if (picker != null && picker.value() != parent_id) patch["parent_id"] <- picker.value()
        if (topic != null && topic.get_text() != original_topic) patch["topic"] <- topic.get_text()
        if (slow != null && slow.get_value_as_int() != original_slow) patch["rate_limit_per_user"] <- slow.get_value_as_int()
        if (nsfw != null && nsfw.get_active() != original_nsfw) patch["nsfw"] <- nsfw.get_active()
        return patch
    }
    return finish_channel_form(form, actions, gid, cid, moving ? "Move Channel" : "Save Changes",
        fields, picker, name, !moving && !category)
}

return {
    open_settings_dialog = open_settings_dialog,
    open_quick_switcher = open_quick_switcher,
    open_edit_guild_dialog = open_edit_guild_dialog,
    open_create_channel_dialog = open_create_channel_dialog,
    open_edit_channel_dialog = open_edit_channel_dialog,
}
