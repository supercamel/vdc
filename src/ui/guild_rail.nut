// Server navigation, vertical in Official and horizontal in VDC.

local Gtk = import("Gtk", "4.0")
local Icon = import("../app_icon.nut")
local ServerMenu = import("server_menu.nut")
local W   = import("widgets.nut")

class GuildRail {
    state = null
    media = null
    actions = null

    root = null
    list_box = null
    item_widgets = null   // key ("__dm" or gid) -> { btn, pill }
    active_key = null
    menu = null
    refresh_timer = 0
    horizontal = false
    home = null
    scroll = null

    constructor(app_state, media_cache, app_actions) {
        state = app_state
        media = media_cache
        actions = app_actions

        root = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        root.add_css_class("guild-rail")
        _vertical()

        local self = this
        item_widgets = {}
        state.bus.on("ready", function(_) { self.schedule_refresh(10) })
        state.bus.on("guilds_updated", function(_) { self.schedule_refresh(50) })
        state.bus.on("guild_selected", function(gid) {
            local previous = self.active_key
            self.active_key = gid != null ? gid : "__dm"
            self._update_item(previous)
            self._update_item(self.active_key)
            self.reveal_selected()
        })
        state.bus.on("channel_selected", function(_) { self._update_item(self.active_key) })
        state.bus.on("message_created", function(msg) {
            if (msg == null || !("channel_id" in msg)) return
            local cid = msg.channel_id.tostring()
            if (cid == self.state.selected_channel_id) return
            local ch = self.state.channels.get(cid, null)
            local gid = ch != null ? ch.get("guild_id", null) : msg.get("guild_id", null)
            self._update_item(gid != null ? gid.tostring() : "__dm")
        })
    }

    function _vertical() {
        local callbacks = actions
        root.set_size_request(68, -1)
        root.set_hexpand(false)

        scroll = Gtk.ScrolledWindow.new()
        // Keep native scrolling without a scrollbar intercepting server clicks.
        scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.external)
        scroll.set_min_content_width(68)
        scroll.set_max_content_width(68)
        scroll.set_vexpand(true)
        scroll.set_hexpand(false)

        list_box = Gtk.Box.new(Gtk.Orientation.vertical, 8)
        list_box.set_margin_top(4)
        list_box.set_margin_bottom(8)
        scroll.set_child(list_box)
        root.append(scroll)

        // Bottom quick buttons (Quick Switcher & Settings)
        local bottom = Gtk.Box.new(Gtk.Orientation.vertical, 6)
        bottom.set_margin_top(6)
        bottom.set_margin_bottom(8)
        bottom.set_halign(Gtk.Align.center)

        local quick_btn = Gtk.Button.new_with_label("⌘")
        quick_btn.add_css_class("guild-btn")
        quick_btn.set_size_request(44, 44)
        quick_btn.set_halign(Gtk.Align.center)
        quick_btn.set_valign(Gtk.Align.center)
        quick_btn.set_tooltip_text("Quick Switcher (Ctrl+K)")
        quick_btn.connect("clicked", function() {
            callbacks.open_quick_switcher()
        })
        bottom.append(quick_btn)

        local login_btn = Gtk.Button.new_with_label("🔑")
        login_btn.add_css_class("guild-btn")
        login_btn.set_size_request(44, 44)
        login_btn.set_halign(Gtk.Align.center)
        login_btn.set_valign(Gtk.Align.center)
        login_btn.set_tooltip_text("Connect / Switch Account")
        login_btn.connect("clicked", function() {
            callbacks.open_login()
        })
        bottom.append(login_btn)

        root.append(bottom)
    }

    function set_horizontal(enabled) {
        if (horizontal == enabled) return
        if (menu != null) menu.popdown()
        horizontal = enabled
        W.clear_box(root)
        root.set_orientation(enabled ? Gtk.Orientation.horizontal : Gtk.Orientation.vertical)
        root.set_spacing(enabled ? 8 : 0)
        root.set_hexpand(enabled)
        root.set_vexpand(false)
        home = null
        if (enabled) _horizontal()
        else _vertical()
        refresh()
    }

    function _horizontal() {
        root.set_size_request(-1, -1)
        home = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
        root.append(home)
        home.set_vexpand(false)
        scroll = Gtk.ScrolledWindow.new()
        scroll.set_policy(Gtk.PolicyType.external, Gtk.PolicyType.never)
        scroll.set_hexpand(true)
        scroll.set_vexpand(false)
        scroll.set_min_content_width(56)
        scroll.set_min_content_height(54)
        list_box = Gtk.Box.new(Gtk.Orientation.horizontal, 9)
        scroll.set_child(list_box)
        local adj = scroll.get_hadjustment()
        local wheel = Gtk.EventControllerScroll.new(Gtk.EventControllerScrollFlags.vertical)
        wheel.connect("scroll", function(dx, dy) {
            if (!dy || adj.get_upper() <= adj.get_page_size()) return false
            adj.set_value(adj.get_value() + dy * 54)
            return true
        })
        scroll.add_controller(wheel)
        local arrow = function(icon, step, title) {
            local btn = Gtk.Button.new_from_icon_name(icon)
            btn.add_css_class("icon-btn")
            btn.add_css_class("dock-arrow")
            btn.set_valign(Gtk.Align.center)
            btn.set_tooltip_text(title)
            btn.connect("clicked", function() {
                adj.set_value(adj.get_value() + step * max(54, adj.get_page_size()-54))
            })
            return btn
        }
        local left = arrow("go-previous-symbolic", -1, "Previous servers")
        local right = arrow("go-next-symbolic", 1, "More servers")
        root.append(left)
        root.append(scroll)
        root.append(right)
        local update = function() {
            left.set_sensitive(adj.get_value() > 0)
            right.set_sensitive(adj.get_value() + adj.get_page_size() < adj.get_upper()-1)
        }
        adj.connect("changed", update)
        adj.connect("value-changed", update)
        update()

        local jump = Gtk.Button.new()
        jump.add_css_class("dock-jump")
        jump.set_valign(Gtk.Align.center)
        jump.set_tooltip_text("Quick Switcher (Ctrl+K)")
        local line = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
        line.append(Gtk.Image.new_from_icon_name("system-search-symbolic"))
        line.append(Gtk.Label.new("Jump to…"))
        line.append(W.make_label("Ctrl K", "dock-key"))
        jump.set_child(line)
        local self = this
        jump.connect("clicked", function() { self.actions.open_quick_switcher() })
        root.append(jump)
        local account = Gtk.Button.new_from_icon_name("system-switch-user-symbolic")
        account.add_css_class("icon-btn")
        account.set_valign(Gtk.Align.center)
        account.set_tooltip_text("Switch Account")
        account.connect("clicked", function() { self.actions.open_login() })
        root.append(account)
    }

    function reveal_selected() {
        if (!horizontal || active_key == "__dm") return
        local self = this
        sqgi.timeout_add(30, function() {
            if (!self.horizontal || !(self.active_key in self.item_widgets) || self.active_key == "__dm") return false
            local btn = self.item_widgets[self.active_key].btn
            local pos = btn.translate_coordinates(self.list_box, 0, 0)
            if (pos != null && pos.len() >= 2) {
                local x = pos[pos.len()-2]
                self.scroll.get_hadjustment().clamp_page(x, x + btn.get_width())
            }
            return false
        })
    }

    function schedule_refresh(delay_ms = 20) {
        if (refresh_timer != 0) return
        local self = this
        refresh_timer = sqgi.timeout_add(delay_ms, function() {
            self.refresh_timer = 0
            self.refresh()
            return false
        })
    }

    function _unread(key) {
        if (key != "__dm") return state.get_guild_unread_info(key)
        local info = {unread=false, mentions=0}
        foreach (cid in state.dm_channels) {
            if (state.is_channel_unread(cid)) info.unread = true
            info.mentions += state.get_channel_mentions(cid)
        }
        return info
    }

    function _update_item(key) {
        if (key == null || !(key in item_widgets)) return
        local w = item_widgets[key]
        local info = _unread(key)
        if (key == active_key) {
            w.btn.add_css_class("active")
            w.pill.add_css_class("active")
        } else {
            w.btn.remove_css_class("active")
            w.pill.remove_css_class("active")
        }
        if (info.unread && key != active_key) w.pill.add_css_class("unread")
        else w.pill.remove_css_class("unread")
        w.badge.set_visible(info.mentions > 0)
        w.badge.set_label(info.mentions > 99 ? "99+" : info.mentions.tostring())
    }

    function _make_rail_item(item_key, label_text, tooltip, is_active, is_unread, mention_count, icon_url, on_click) {
        local row = Gtk.Box.new(horizontal ? Gtk.Orientation.vertical : Gtk.Orientation.horizontal, 0)
        row.set_halign(Gtk.Align.fill)

        // Left unread/active pill
        local pill = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        pill.add_css_class("guild-pill")
        pill.set_valign(Gtk.Align.center)
        if (is_active) pill.add_css_class("active")
        else if (is_unread) pill.add_css_class("unread")
        if (!horizontal) row.append(pill)
        else pill.set_halign(Gtk.Align.center)

        local overlay = Gtk.Overlay.new()
        overlay.set_hexpand(!horizontal)
        overlay.set_vexpand(horizontal)
        overlay.set_halign(Gtk.Align.center)
        overlay.set_valign(Gtk.Align.center)

        local btn = Gtk.Button.new()
        btn.add_css_class("guild-btn")
        if (is_active) btn.add_css_class("active")
        btn.set_size_request(44, 44)
        btn.set_halign(Gtk.Align.center)
        btn.set_valign(Gtk.Align.center)
        btn.set_overflow(Gtk.Overflow.hidden)
        btn.set_tooltip_text(tooltip)
        if (item_key == "__dm" && horizontal) {
            local brand = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
            brand.append(Icon.badge(38))
            local titles = Gtk.Box.new(Gtk.Orientation.vertical, 0)
            titles.set_valign(Gtk.Align.center)
            titles.append(W.make_label("VDC", "dock-title"))
            titles.append(W.make_label("Direct messages", "dock-subtitle"))
            brand.append(titles)
            btn.set_child(brand)
            btn.add_css_class("dock-home")
        } else {
            btn.set_child(item_key == "__dm" ? Icon.badge(38) : Gtk.Label.new(label_text))
            if (horizontal) btn.add_css_class("dock-color-" + (media.color_index_for_id(item_key) % 5))
        }
        btn.connect("clicked", on_click)
        if (item_key != "__dm") {
            local self = this
            local anchor = W.weak_object(btn)
            local click = Gtk.GestureClick.new()
            click.set_button(3)
            click.connect("pressed", function(n, x, y) {
                if (n == 1 && item_key in self.state.guilds)
                    self.menu = ServerMenu.open(anchor(), self.state, self.actions, item_key)
            })
            btn.add_controller(click)
        }

        if (icon_url != null) {
            media.load_texture(icon_url, function(tex) {
                if (tex != null) {
                    local img = Gtk.Image.new_from_paintable(tex)
                    img.set_pixel_size(44)
                    img.set_size_request(44, 44)
                    btn.set_child(img)
                }
            })
        }

        overlay.set_child(btn)

        local badge = Gtk.Label.new(mention_count > 99 ? "99+" : mention_count.tostring())
        badge.set_can_target(false)
        badge.add_css_class("badge-mention")
        badge.set_halign(Gtk.Align.end)
        badge.set_valign(Gtk.Align.end)
        badge.set_visible(mention_count > 0)
        overlay.add_overlay(badge)
        item_widgets[item_key] <- { btn = btn, pill = pill, badge = badge }
        row.append(overlay)
        if (horizontal) row.append(pill)
        return row
    }

    function refresh() {
        if (menu != null && menu.get_visible()) { schedule_refresh(250); return }
        menu = null
        W.clear_box(list_box)
        item_widgets = {}

        // Home / Direct Messages button
        active_key = state.selected_guild_id != null ? state.selected_guild_id : "__dm"
        local dm = _unread("__dm")
        local self = this
        if (horizontal) W.clear_box(home)
        local dm_box = horizontal ? home : list_box
        dm_box.append(_make_rail_item(
            "__dm",
            null,
            "Direct Messages",
            state.selected_guild_id == null,
            dm.unread,
            dm.mentions,
            null,
            function() {
                self.actions.select_guild_and_default_channel(null)
            }
        ))

        // Separator
        if (!horizontal) {
            local sep = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
            sep.add_css_class("rail-sep")
            list_box.append(sep)
        }

        // Guilds
        foreach (gid in state.guild_order) {
            if (!(gid in state.guilds)) continue
            local g = state.guilds[gid]
            local gname = ("name" in g && g.name != null) ? g.name : "Server"
            local uinfo = state.get_guild_unread_info(gid)
            local icon_url = media.guild_icon_url(g, 64)
            local gid_copy = gid
            list_box.append(_make_rail_item(
                gid,
                media.monogram(gname),
                gname,
                state.selected_guild_id == gid,
                uinfo.unread,
                uinfo.mentions,
                icon_url,
                function() {
                    self.actions.select_guild_and_default_channel(gid_copy)
                }
            ))
        }
        reveal_selected()
    }
}

return {
    GuildRail = GuildRail,
}
