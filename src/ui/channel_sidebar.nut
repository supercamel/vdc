// src/ui/channel_sidebar.nut — 240px Server Channels / DMs Sidebar + User Panel

local Settings = import("../server_settings.nut")
local Gtk = import("Gtk", "4.0")
local Gdk = import("Gdk", "4.0")
local GLib = import("GLib")
local CHANNEL_MIME = "application/x-vdc-channel"
local W   = import("widgets.nut")
local MemberMenu = import("member_menu.nut")

class ChannelSidebar {
    state = null
    media = null
    actions = null

    root = null
    navigation = null
    header_title = null
    header_menu_btn = null
    edit_server_btn = null
    list_box = null
    voice_slot = null
    user_panel = null
    collapsed_categories = null
    refresh_timer = 0
    dragged_channel = null
    dm_menu = null
    channel_rows = null
    active_id = null
    refresh_delay = 0

    constructor(app_state, media_cache, app_actions) {
        state = app_state
        media = media_cache
        actions = app_actions
        collapsed_categories = {}
        channel_rows = {}

        root = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        root.add_css_class("channel-sidebar")
        root.set_size_request(240, -1)
        root.set_hexpand(false)
        navigation = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        root.append(navigation)

        // Header
        local header = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        header.add_css_class("guild-header")
        header.set_vexpand(false)

        header_title = W.make_label("Direct Messages", "guild-title", true)
        header_title.set_single_line_mode(true)
        header_title.set_hexpand(true)
        header.append(header_title)

        local self = this
        edit_server_btn = Gtk.Button.new_from_icon_name("emblem-system-symbolic")
        edit_server_btn.add_css_class("icon-btn")
        edit_server_btn.set_tooltip_text("Edit Server")
        edit_server_btn.set_visible(false)
        edit_server_btn.connect("clicked", function() {
            self.actions.open_edit_guild(self.state.selected_guild_id)
        })
        header.append(edit_server_btn)

        header_menu_btn = Gtk.Button.new_with_label("⋯")
        header_menu_btn.add_css_class("icon-btn")
        header_menu_btn.set_tooltip_text("Server Actions")
        header_menu_btn.connect("clicked", function() {
            self._open_header_menu()
        })
        header.append(header_menu_btn)

        navigation.append(header)

        // Scrollable channel / DM list
        local scroll = Gtk.ScrolledWindow.new()
        scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
        scroll.set_min_content_width(240)
        scroll.set_max_content_width(240)
        scroll.set_vexpand(true)
        scroll.set_hexpand(false)

        list_box = Gtk.Box.new(Gtk.Orientation.vertical, 2)
        list_box.set_margin_top(6)
        list_box.set_margin_bottom(8)
        scroll.set_child(list_box)
        navigation.append(scroll)

        // Slot for Voice Connected / Stream Dock (mounted by main.nut)
        voice_slot = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        root.append(voice_slot)

        // Bottom user panel
        user_panel = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        user_panel.add_css_class("user-panel")
        root.append(user_panel)

        state.bus.on("ready", function(_) { self.schedule_refresh(10); self.refresh_user_panel() })
        state.bus.on("guilds_updated", function(gid) {
            if (gid == null || gid == self.state.selected_guild_id) self.schedule_refresh(60)
        })
        state.bus.on("permissions_updated", function(gid) {
            if (gid == self.state.selected_guild_id) self.schedule_refresh(5)
        })
        state.bus.on("channel_placed", function(parent_id) {
            self.collapsed_categories[parent_id] <- false
        })
        state.bus.on("channels_updated", function(d) {
            if (d == null || !("guild_id" in d) || d.guild_id == self.state.selected_guild_id)
                self.schedule_refresh(40)
        })
        state.bus.on("guild_selected", function(_) { self.schedule_refresh(5) })
        state.bus.on("channel_selected", function(cid) {
            local previous = self.active_id
            self.active_id = cid
            self._update_row(previous)
            self._update_row(cid)
        })
        state.bus.on("message_created", function(msg) {
            if (msg == null || !("channel_id" in msg)) return
            local cid = msg.channel_id.tostring()
            self._update_row(cid)
            if (self.state.selected_guild_id == null && cid in self.channel_rows) self.schedule_refresh(200)
        })
        state.bus.on("presence_updated", function(uid) {
            if (self.state.me != null && self.state.me.id == uid) self.refresh_user_panel()
            if (self.state.selected_guild_id == null) self.schedule_refresh(300)
        })
        state.bus.on("me_updated", function(_) { self.refresh_user_panel() })
        state.bus.on("connection_changed", function(_) { self.refresh_user_panel() })

        refresh_user_panel()
    }

    function schedule_refresh(delay_ms = 10) {
        if (refresh_timer != 0) {
            if (delay_ms >= refresh_delay) return
            sqgi.source_remove(refresh_timer)
        }
        refresh_delay = delay_ms
        local self = this
        refresh_timer = sqgi.timeout_add(delay_ms, function() {
            self.refresh_timer = 0
            self.refresh()
            return false
        })
    }

    function _open_header_menu() {
        local pop = Gtk.Popover.new()
        local box = Gtk.Box.new(Gtk.Orientation.vertical, 4)
        box.set_margin_top(6)
        box.set_margin_bottom(6)
        box.set_margin_start(6)
        box.set_margin_end(6)

        local self = this
        local mark_btn = Gtk.Button.new_with_label("Mark All Channels Read")
        mark_btn.add_css_class("channel-row")
        mark_btn.connect("clicked", function() {
            pop.popdown()
            self.actions.mark_current_guild_read()
        })
        box.append(mark_btn)

        if (state.selected_guild_id != null) {
            local gid = state.selected_guild_id
            if (state.can_manage_guild(gid)) {
                local edit_srv_btn = Gtk.Button.new_with_label("⚙ Edit Server")
                edit_srv_btn.add_css_class("channel-row")
                edit_srv_btn.connect("clicked", function() {
                    pop.popdown()
                    self.actions.open_edit_guild(gid)
                })
                box.append(edit_srv_btn)
            }
            if (state.can_manage_channels(gid)) {
                local new_ch_btn = Gtk.Button.new_with_label("＋ Create Channel")
                new_ch_btn.add_css_class("channel-row")
                new_ch_btn.connect("clicked", function() {
                    pop.popdown()
                    self.actions.open_create_channel(gid)
                })
                box.append(new_ch_btn)

                local new_cat_btn = Gtk.Button.new_with_label("＋ Create Category")
                new_cat_btn.add_css_class("channel-row")
                new_cat_btn.connect("clicked", function() {
                    pop.popdown()
                    self.actions.open_create_channel(gid, null, true)
                })
                box.append(new_cat_btn)
            }
            local copy_id_btn = Gtk.Button.new_with_label("Copy Server ID")
            copy_id_btn.add_css_class("channel-row")
            copy_id_btn.connect("clicked", function() {
                pop.popdown()
                W.copy_to_clipboard(gid)
            })
            box.append(copy_id_btn)
        }

        local switcher_btn = Gtk.Button.new_with_label("Quick Switcher (Ctrl+K)")
        switcher_btn.add_css_class("channel-row")
        switcher_btn.connect("clicked", function() {
            pop.popdown()
            self.actions.open_quick_switcher()
        })
        box.append(switcher_btn)

        pop.set_child(box)
        W.attach_popover(pop, header_menu_btn)
        pop.popup()
    }

    function _channel_icon(ctype) {
        if (ctype == 2 || ctype == 13) return "🔊"
        if (ctype == 5) return "📢"
        if (ctype == 15) return "💬"
        if (ctype == 11 || ctype == 12) return "🧵"
        return "#"
    }

    function _update_row(cid) {
        if (cid == null || !(cid in channel_rows)) return
        local row = channel_rows[cid]
        local active = state.selected_channel_id == cid
        if (active) row.btn.add_css_class("active")
        else row.btn.remove_css_class("active")
        if (!active && state.is_channel_unread(cid)) row.btn.add_css_class("unread")
        else row.btn.remove_css_class("unread")
        local count = state.get_channel_mentions(cid)
        if (count && row.badge == null) {
            row.badge = Gtk.Label.new("")
            row.badge.add_css_class("badge-mention")
            row.btn.get_child().append(row.badge)
        }
        if (row.badge != null) {
            row.badge.set_label(count.tostring())
            row.badge.set_visible(count > 0)
        }
    }

    function _make_channel_button(ch) {
        local cid = ch.id.tostring()
        local ctype = ("type" in ch && ch.type != null) ? ch.type : 0
        local is_active = (state.selected_channel_id == cid)
        local is_unread = state.is_channel_unread(cid)
        local mentions = state.get_channel_mentions(cid)

        local btn = Gtk.Button.new()
        btn.add_css_class("channel-row")
        if (is_active) btn.add_css_class("active")
        else if (is_unread) btn.add_css_class("unread")

        local hbox = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        local icon = Gtk.Label.new(_channel_icon(ctype))
        hbox.append(icon)

        local name_lbl = W.make_label(state.get_channel_display_name(ch), null, true)
        name_lbl.set_hexpand(true)
        hbox.append(name_lbl)

        local badge = null
        if (mentions > 0) {
            badge = Gtk.Label.new(mentions.tostring())
            badge.add_css_class("badge-mention")
            hbox.append(badge)
        }
        channel_rows[cid] <- {btn=btn, badge=badge}

        btn.set_child(hbox)
        local self = this
        local ch_gid = ("guild_id" in ch && ch.guild_id != null) ? ch.guild_id.tostring() : state.selected_guild_id
        btn.connect("clicked", function() {
            if (ctype == 2 || ctype == 13) {
                self.actions.join_voice_channel(ch_gid, cid, self.state.get_channel_display_name(ch))
            } else {
                self.actions.open_channel(cid)
            }
        })

        // Right-click on any manageable channel to edit it
        if (state.can_edit_channel(cid)) {
            if (state.can_categorize(ch)) _add_drag_source(btn, cid)
            local rclick = Gtk.GestureClick.new()
            rclick.set_button(3)
            local cid_copy = cid
            rclick.connect("pressed", function(n_press, x, y) {
                self.actions.open_edit_channel(cid_copy)
            })
            btn.add_controller(rclick)
        }

        return btn
    }

    function _add_drag_source(btn, cid) {
        local source = Gtk.DragSource.new()
        source.set_actions(Gdk.DragAction.move)
        source.set_content(Gdk.ContentProvider.new_for_bytes(CHANNEL_MIME, GLib.Bytes.new(cid)))
        local self = this
        local get_source = W.weak_object(source)
        source.connect("drag-begin", function(drag) {
            self.dragged_channel = cid
            local controller = get_source()
            controller.set_icon(Gtk.WidgetPaintable.new(controller.get_widget()), 12, 12)
        })
        source.connect("drag-end", function(drag, deleted) {
            self.dragged_channel = null
            self.schedule_refresh()
        })
        btn.add_controller(source)
    }

    function _can_drop(gid, cat_id) {
        local cid = dragged_channel
        if (state.selected_guild_id != gid || !state.can_edit_channel(cid)) return false
        local ch = state.channels[cid]
        return ch.guild_id.tostring() == gid && state.can_categorize(ch) &&
            (!("parent_id" in ch) || ch.parent_id == null || ch.parent_id.tostring() != cat_id) &&
            state.can_place_channel(gid, cat_id)
    }

    function _add_drop_target(row, gid, cat_id) {
        local target = Gtk.DropTargetAsync.new(null, Gdk.DragAction.move)
        target.set_formats(Gdk.ContentFormats.new([CHANNEL_MIME]))
        local self = this
        local get_row = W.weak_object(row)
        target.connect("accept", function(drop) {
            return drop.get_drag() != null && self._can_drop(gid, cat_id)
        })
        target.connect("drag-enter", function(drop, x, y) {
            get_row().add_css_class("category-drop")
            return Gdk.DragAction.move
        })
        target.connect("drag-motion", function(drop, x, y) { return Gdk.DragAction.move })
        target.connect("drag-leave", function(drop) { get_row().remove_css_class("category-drop") })
        target.connect("drop", function(drop, x, y) {
            get_row().remove_css_class("category-drop")
            if (!self._can_drop(gid, cat_id)) return false
            local cid = self.dragged_channel
            drop.finish(Gdk.DragAction.move)
            self.actions.open_edit_channel(cid, cat_id)
            return true
        })
        row.add_controller(target)
    }

    function _category_row(gid, cat, collapsed, manageable) {
        local cat_id = cat.id.tostring()
        local name = ("name" in cat && cat.name != null) ? cat.name : "Category"
        local row = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
        local toggle = Gtk.Button.new()
        toggle.add_css_class("category-btn")
        toggle.set_hexpand(true)
        toggle.set_child(W.make_label((collapsed ? "▸ " : "▾ ") + name.toupper(), null, true))
        local self = this
        toggle.connect("clicked", function() {
            self.collapsed_categories[cat_id] <- !collapsed
            self.refresh()
        })
        row.append(toggle)
        if (manageable) {
            local add = Gtk.Button.new_from_icon_name("list-add-symbolic")
            add.add_css_class("category-btn")
            add.set_tooltip_text("Create Channel in " + name)
            add.connect("clicked", function() { self.actions.open_create_channel(gid, cat_id) })
            row.append(add)

            local menu = Gtk.GestureClick.new()
            local anchor = W.weak_object(toggle)
            menu.set_button(3)
            menu.connect("pressed", function(n, x, y) {
                local pop = Gtk.Popover.new()
                local box = Gtk.Box.new(Gtk.Orientation.vertical, 4)
                local create = Gtk.Button.new_with_label("Create Channel")
                create.add_css_class("channel-row")
                create.connect("clicked", function() {
                    pop.popdown()
                    self.actions.open_create_channel(gid, cat_id)
                })
                box.append(create)
                local edit = Gtk.Button.new_with_label("Edit Category")
                edit.add_css_class("channel-row")
                edit.connect("clicked", function() {
                    pop.popdown()
                    self.actions.open_edit_channel(cat_id)
                })
                box.append(edit)
                pop.set_child(box)
                W.attach_popover(pop, anchor())
                pop.popup()
            })
            toggle.add_controller(menu)
            _add_drop_target(row, gid, cat_id)
        }
        return row
    }

    function refresh() {
        // A message or presence update must not remove a running drag's source.
        if (dragged_channel != null) return
        if (dm_menu != null && dm_menu.get_visible() && state.selected_guild_id == null) {
            schedule_refresh(300)
            return
        }
        channel_rows = {}
        active_id = state.selected_channel_id
        W.clear_box(list_box)
        edit_server_btn.set_visible(state.can_manage_guild(state.selected_guild_id))

        if (state.selected_guild_id == null) {
            header_title.set_label("Direct Messages")
            _render_dm_list()
            return
        }

        local gid = state.selected_guild_id
        local g = (gid in state.guilds) ? state.guilds[gid] : null
        header_title.set_label(g != null && "name" in g ? g.name : "Server")
        _render_guild_channels(gid)
    }

    function _render_dm_list() {
        local self = this

        local section = W.make_label("DIRECT MESSAGES", "member-group-title")
        list_box.append(section)

        if (state.dm_channels.len() == 0) {
            local empty = W.make_label("No conversations yet", "chat-header-topic")
            empty.set_margin_start(12)
            empty.set_margin_top(8)
            list_box.append(empty)
            return
        }

        foreach (cid in state.get_sorted_dm_channels()) {
            if (!(cid in state.channels)) continue
            local ch = state.channels[cid]
            local is_active = (state.selected_channel_id == cid)
            local is_unread = state.is_channel_unread(cid)

            local btn = Gtk.Button.new()
            btn.add_css_class("channel-row")
            if (is_active) btn.add_css_class("active")
            else if (is_unread) btn.add_css_class("unread")

            local hbox = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
            local recipient = null
            if ("recipients" in ch && typeof(ch.recipients) == "array" && ch.recipients.len() > 0) {
                recipient = ch.recipients[0]
            }
            local status = (recipient != null && "id" in recipient) ? state.get_presence(recipient.id).status : "offline"
            hbox.append(W.make_avatar(media, recipient, 28, status))

            local name_lbl = W.make_label(state.get_channel_display_name(ch), null, true)
            name_lbl.set_hexpand(true)
            hbox.append(name_lbl)

            local mentions = state.get_channel_mentions(cid)
            local badge = null
            if (mentions > 0) {
                badge = Gtk.Label.new(mentions.tostring())
                badge.add_css_class("badge-mention")
                hbox.append(badge)
            }
            channel_rows[cid] <- {btn=btn, badge=badge}

            btn.set_child(hbox)
            local cid_copy = cid
            btn.connect("clicked", function() {
                self.actions.open_channel(cid_copy)
            })
            // A group DM has no single recipient to target with personal actions.
            if (ch.get("type", null) == 1 && recipient != null && "id" in recipient) {
                local uid = recipient.id.tostring()
                local anchor = W.weak_object(btn)
                local click = Gtk.GestureClick.new()
                click.set_button(3)
                click.connect("pressed", function(n, x, y) {
                    if (n != 1) return
                    self.dm_menu = MemberMenu.open(anchor(), self.state, self.media, self.actions, null, uid, cid_copy)
                    if (self.dm_menu != null) self.dm_menu.connect("closed", function() { self.dm_menu = null })
                })
                btn.add_controller(click)
            }
            list_box.append(btn)
        }
    }

    function _render_guild_channels(gid) {
        if (!(gid in state.guild_channels)) return
        local cids = state.guild_channels[gid]

        local categories = state.channel_categories(gid)
        local cat_ids = {}
        local uncategorized = []
        local by_parent = {}
        foreach (cat in categories) cat_ids[cat.id.tostring()] <- true

        foreach (cid in cids) {
            if (!(cid in state.channels)) continue
            local ch = state.channels[cid]
            local ctype = ("type" in ch && ch.type != null) ? ch.type : 0
            if (ctype == 4) continue
            if (!state.can_view_channel(ch, gid)) continue
            if (cid != state.selected_channel_id && !Settings.visible(state, gid, ch)) continue
            local pid = ("parent_id" in ch && ch.parent_id != null) ? ch.parent_id.tostring() : null
            if (pid == null || !(pid in cat_ids)) {
                uncategorized.append(ch)
            } else {
                if (!(pid in by_parent)) by_parent[pid] <- []
                by_parent[pid].append(ch)
            }
        }

        // Official Discord channel ordering:
        // 1. Type group: text/announcement/forum/media (0) before voice/stage (1)
        // 2. Position ascending
        // 3. Channel snowflake ID ascending
        local self = this
        local type_group = function(ch) {
            local t = ("type" in ch && ch.type != null) ? ch.type : 0
            return (t == 2 || t == 13) ? 1 : 0
        }

        local sort_channels = function(a, b) {
            local ga = type_group(a)
            local gb = type_group(b)
            if (ga != gb) return ga <=> gb
            return self.state.channel_order(a, b)
        }

        uncategorized.sort(sort_channels)

        local rows = clone uncategorized

        foreach (cat in categories) {
            local cat_id = cat.id.tostring()
            local manageable = state.can_place_channel(gid, cat_id)
            // Keep empty categories available to people who can add the first channel.
            if (!(cat_id in by_parent) && (!manageable || !Settings.visible(state, gid, cat))) continue
            local collapsed = (cat_id in collapsed_categories) && collapsed_categories[cat_id]
            rows.append({category=cat, collapsed=collapsed, manageable=manageable})

            if (!collapsed && cat_id in by_parent) {
                local kids = by_parent[cat_id]
                kids.sort(sort_channels)
                rows.extend(kids)
            }
        }

        local generation = channel_rows
        W.render_batches(rows, @() self.channel_rows == generation && self.state.selected_guild_id == gid,
            function(item) {
                if ("category" in item) self.list_box.append(self._category_row(gid, item.category, item.collapsed, item.manageable))
                else self._append_channel_with_voice(gid, item)
            })
    }

    function _append_channel_with_voice(gid, ch) {
        list_box.append(_make_channel_button(ch))
        local ctype = ("type" in ch && ch.type != null) ? ch.type : 0
        local cid = ch.id.tostring()
        if ((ctype == 2 || ctype == 13) && gid in state.voice_states && cid in state.voice_states[gid]) {
            foreach (uid in state.voice_states[gid][cid]) {
                local vrow = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
                vrow.add_css_class("voice-member-row")
                vrow.append(W.make_avatar(media, state.get_user(uid), 18, null))
                local name = W.make_label(state.get_display_name(uid, gid), null, true)
                name.set_hexpand(true)
                vrow.append(name)
                if (gid in state.voice_media && uid in state.voice_media[gid] &&
                    state.me != null && uid != state.me.id.tostring()) {
                    local feed = state.voice_media[gid][uid]
                    if (feed.camera) vrow.append(_watch_button(gid, cid, uid, false))
                    if (feed.screen) vrow.append(_watch_button(gid, cid, uid, true))
                }
                list_box.append(vrow)
            }
        }
    }

    function _watch_button(gid, cid, uid, screen) {
        local btn = Gtk.Button.new_with_label(screen ? "LIVE" : "Cam")
        btn.add_css_class("reaction-pill")
        if (screen) btn.add_css_class("destructive-action")
        btn.set_tooltip_text(screen ? "Watch screen share" : "Watch webcam")
        local self = this
        btn.connect("clicked", function() { self.actions.watch_video(gid, cid, uid, screen) })
        return btn
    }

    function refresh_user_panel() {
        W.clear_box(user_panel)

        local me_btn = Gtk.Button.new()
        me_btn.add_css_class("icon-btn")
        me_btn.set_hexpand(true)
        me_btn.set_tooltip_text("Change Status · Right-click for server profile")

        local hbox = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        hbox.append(W.make_avatar(media, state.me, 32, state.my_status))

        local vbox = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        local uname = (state.me != null) ? state.get_display_name(state.me.id) : "Not signed in"
        vbox.append(W.make_label(uname, "user-panel-name", true))

        local sub_text = state.my_status
        if (state.my_custom_status != "") sub_text = state.my_custom_status
        else if (state.mode == "connecting") sub_text = "Connecting..."
        else if (state.mode == "disconnected") sub_text = "Offline"
        vbox.append(W.make_label(sub_text, "user-panel-sub", true))
        hbox.append(vbox)

        me_btn.set_child(hbox)
        local self = this
        local anchor = W.weak_object(me_btn)
        me_btn.connect("clicked", function() {
            self._open_status_popover(anchor())
        })
        local context = Gtk.GestureClick.new()
        context.set_button(3)
        context.connect("pressed", function(n, x, y) {
            local gid = self.state.selected_guild_id
            if (n == 1 && gid != null && self.state.me != null)
                MemberMenu.open(anchor(), self.state, self.media, self.actions, gid, self.state.me.id.tostring())
        })
        me_btn.add_controller(context)
        user_panel.append(me_btn)

        local settings_btn = Gtk.Button.new_with_label("⚙")
        settings_btn.add_css_class("icon-btn")
        settings_btn.set_tooltip_text("User Settings (Ctrl+,)")
        settings_btn.connect("clicked", function() {
            self.actions.open_settings()
        })
        user_panel.append(settings_btn)
    }

    function _open_status_popover(parent_btn) {
        local pop = Gtk.Popover.new()
        local box = Gtk.Box.new(Gtk.Orientation.vertical, 6)
        box.set_margin_top(8)
        box.set_margin_bottom(8)
        box.set_margin_start(8)
        box.set_margin_end(8)
        box.set_size_request(210, -1)

        local statuses = [
            { id = "online", label = "🟢 Online" },
            { id = "idle", label = "🌙 Idle" },
            { id = "dnd", label = "⛔ Do Not Disturb" },
            { id = "invisible", label = "⚪ Invisible" },
        ]
        local self = this
        foreach (st in statuses) {
            local b = Gtk.Button.new_with_label(st.label)
            b.add_css_class("channel-row")
            local st_id = st.id
            b.connect("clicked", function() {
                pop.popdown()
                self.actions.set_status(st_id, self.state.my_custom_status)
            })
            box.append(b)
        }

        local entry = Gtk.Entry.new()
        entry.set_placeholder_text("Set custom status...")
        entry.set_text(state.my_custom_status)
        entry.connect("activate", function() {
            pop.popdown()
            self.actions.set_status(self.state.my_status, entry.get_text())
        })
        box.append(entry)

        pop.set_child(box)
        W.attach_popover(pop, parent_btn)
        pop.popup()
    }
}

return {
    ChannelSidebar = ChannelSidebar,
}
