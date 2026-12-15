// Keep the chat, composer, voice controls and roster alive across layout changes.
local Gtk = import("Gtk", "4.0")
local W = import("widgets.nut")
local Settings = import("../server_settings.nut")

function available(state, cid) {
    local ch = state.channels.get(cid, null)
    if (ch == null) return false
    local kind = ch.get("type", 0)
    if (kind == 1 || kind == 3) return state.dm_channels.find(cid) != null
    local gid = ch.get("guild_id", null)
    return (kind == 0 || kind == 5) && gid != null && gid in state.guilds &&
        state.can_view_channel(ch, gid) && Settings.visible(state, gid, ch)
}

// Only examine known unread entries. Opening the inbox never fetches messages
// or acknowledges anything until the user opens a conversation.
function unread(state, count_only=false) {
    local items = []
    local count = 0
    foreach (cid, read in state.read_states) {
        if (!state.is_channel_unread(cid) || !available(state, cid)) continue
        local ch = state.channels[cid]
        local gid = ch.get("guild_id", null)
        local mentions = state.get_channel_mentions(cid)
        if (gid != null && mentions == 0) {
            local prefs = state.guild_settings.get(gid, {})
            if (Settings.muted(prefs)) continue
            local overrides = Settings.overrides(prefs, ch)
            if (Settings.muted(overrides[0]) || Settings.muted(overrides[1])) continue
        }
        count++
        if (count_only) continue
        local last = ch.get("last_message_id", null)
        items.append({cid=cid, priority=mentions > 0 ? 0 : (gid == null ? 1 : 2),
            last=last == null ? cid : last.tostring()})
    }
    if (count_only) return count
    items.sort(function(a,b) {
        if (a.priority != b.priority) return a.priority <=> b.priority
        if (a.last.len() != b.last.len()) return b.last.len() <=> a.last.len()
        return b.last <=> a.last
    })
    return items
}

class Layout {
    state = null
    actions = null
    rail = null
    sidebar = null
    chat = null
    members = null
    root = null
    body = null
    modern = false
    tabs = null
    buttons = null
    page = "channels"
    inbox = null
    inbox_list = null
    inbox_timer = 0
    inbox_rows = null
    inbox_limit = 0
    nav = null
    scope = null
    back = null
    forward = null
    history = null
    position = -1
    opening_inbox = false

    constructor(model, callbacks, servers, channels, feed, roster) {
        state = model
        actions = callbacks
        rail = servers
        sidebar = channels
        chat = feed
        members = roster
        history = []
        root = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        root.set_vexpand(true)
        body = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
        body.set_vexpand(true)
        root.append(body)
        foreach (view in [rail, sidebar, chat, members]) body.append(view.root)

        local self = this
        tabs = Gtk.Box.new(Gtk.Orientation.horizontal, 3)
        tabs.add_css_class("layout-tabs")
        buttons = {}
        foreach (entry in [["channels","Channels"], ["inbox","Inbox"], ["people","People"]]) {
            local key = entry[0]
            local btn = Gtk.Button.new_with_label(entry[1])
            btn.set_hexpand(true)
            btn.connect("clicked", function() { self.show_page(key) })
            tabs.append(btn)
            buttons[key] <- btn
        }
        buttons.inbox.set_tooltip_text("Unread and recent conversations (Ctrl+I)")
        inbox = Gtk.ScrolledWindow.new()
        inbox.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
        inbox.set_vexpand(true)
        inbox_list = Gtk.Box.new(Gtk.Orientation.vertical, 2)
        inbox.set_child(inbox_list)
        local adj = inbox.get_vadjustment()
        adj.connect("value-changed", function() {
            if (self.page == "inbox" && adj.get_value() > 0 &&
                adj.get_value() + adj.get_page_size() >= adj.get_upper()-250) self._more()
        })
        sidebar.root.prepend(inbox)
        sidebar.root.prepend(tabs)
        inbox.set_visible(false)
        tabs.set_visible(false)

        nav = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
        back = Gtk.Button.new_from_icon_name("go-previous-symbolic")
        forward = Gtk.Button.new_from_icon_name("go-next-symbolic")
        back.set_tooltip_text("Back (Alt+Left)")
        forward.set_tooltip_text("Forward (Alt+Right)")
        back.connect("clicked", function() { self.move(-1) })
        forward.connect("clicked", function() { self.move(1) })
        foreach (b in [back, forward]) {
            b.add_css_class("icon-btn")
            b.set_valign(Gtk.Align.center)
            nav.append(b)
        }
        scope = W.make_label("", "chat-header-topic", true)
        scope.set_single_line_mode(true)
        scope.set_max_width_chars(24)
        scope.set_visible(false)
        chat.header.prepend(scope)
        chat.header.prepend(nav)
        nav.set_visible(false)

        state.bus.on("channel_selected", function(cid) { self.record(cid) })
        state.bus.on("guild_selected", function(gid) {
            if (self.modern) self.show_page(self.opening_inbox ? "inbox" : "channels")
        })
        foreach (event in ["ready","channels_updated","permissions_updated"])
            state.bus.on(event, function(_) { self.schedule_inbox() })
        state.bus.on("guilds_updated", function(_) {
            self.update_scope()
            self.schedule_inbox()
        })
        state.bus.on("message_created", function(msg) {
            if (msg != null && msg.get("channel_id", null) != self.state.selected_channel_id) self.schedule_inbox()
        })
        state.bus.on("data_reset", function(_) {
            self.history.clear()
            self.position = -1
            self.inbox_rows = null
            self.buttons.inbox.set_label("Inbox")
            W.clear_box(self.inbox_list)
            if (self.modern) self.show_page("channels")
            self.update_arrows()
        })
        apply(state.config.get("layout", "official"))
    }

    function apply(mode) {
        local enabled = mode == "vdc"
        if (enabled == modern) return
        modern = enabled
        if (modern) {
            root.add_css_class("vdc")
            body.remove(rail.root)
            root.prepend(rail.root)
            body.remove(members.root)
            sidebar.root.insert_child_after(members.root, tabs)
        } else {
            root.remove_css_class("vdc")
            root.remove(rail.root)
            body.prepend(rail.root)
            sidebar.root.remove(members.root)
            body.append(members.root)
        }
        rail.set_horizontal(modern)
        tabs.set_visible(modern)
        nav.set_visible(modern)
        if (modern) {
            chat.search_btn.set_icon_name("system-search-symbolic")
            chat.pins_btn.set_icon_name("view-pin-symbolic")
            chat.members_btn.set_icon_name("system-users-symbolic")
            chat.edit_ch_btn.set_icon_name("emblem-system-symbolic")
        } else {
            chat.search_btn.set_label("🔍")
            chat.pins_btn.set_label("📌")
            chat.members_btn.set_label("👥")
            chat.edit_ch_btn.set_label("⚙")
        }
        show_page("channels")
        update_arrows()
        if (modern) refresh_inbox()
        else W.clear_box(inbox_list)
    }

    function update_scope() {
        local gid = state.selected_guild_id
        local show = modern && page != "channels" && gid != null && gid in state.guilds
        scope.set_visible(show)
        if (show) {
            local name = state.guilds[gid].get("name", "Server")
            scope.set_label(name + "   /")
            scope.set_tooltip_text(name)
        }
    }

    function show_page(name) {
        local previous = page
        local guild = state.selected_guild_id != null
        page = (!modern || (name == "people" && !guild)) ? "channels" : name
        buttons.channels.set_label(guild ? "Channels" : "DMs")
        buttons.people.set_visible(guild)
        chat.members_btn.set_visible(!modern || guild)
        update_scope()
        foreach (key, btn in buttons) {
            if (key == page) btn.add_css_class("selected")
            else btn.remove_css_class("selected")
        }
        inbox.set_visible(page == "inbox")
        sidebar.navigation.set_visible(page == "channels")
        local show = modern ? page == "people" : state.config.get("show_members", true)
        if (show != state.show_members) {
            state.show_members = show
            state.bus.emit("members_toggled", show)
        }
        if (show) chat.members_btn.add_css_class("active")
        else chat.members_btn.remove_css_class("active")
        if (page == "inbox" && previous != page) {
            inbox.get_vadjustment().set_value(0)
            inbox_limit = 0
            refresh_inbox()
        }
    }

    function record(cid) {
        if (cid != null && (position < 0 || history[position] != cid)) {
            history.resize(position+1)
            history.append(cid)
            if (history.len() > 50) history.remove(0)
            position = history.len()-1
        }
        update_arrows()
        schedule_inbox()
    }

    function destination(step) {
        for (local i=position+step; i>=0 && i<history.len(); i+=step)
            if (history[i] != state.selected_channel_id && available(state,history[i])) return i
        return -1
    }

    function update_arrows() {
        if (!modern) return
        back.set_sensitive(destination(-1) >= 0)
        forward.set_sensitive(destination(1) >= 0)
    }

    function move(step) {
        local i = destination(step)
        if (i < 0) return
        position = i
        local cid = history[i]
        actions.jump_to(state.channels[cid].get("guild_id", null), cid)
    }

    function schedule_inbox() {
        if (!modern || inbox_timer) return
        local self = this
        inbox_timer = sqgi.timeout_add(160, function() {
            self.inbox_timer = 0
            if (self.modern) self.refresh_inbox()
            return false
        })
    }

    function _entry(cid) {
        local ch = state.channels[cid]
        local gid = ch.get("guild_id", null)
        local title = state.get_channel_display_name(ch)
        local source = gid == null ? "Direct message" : state.guilds[gid].get("name","Server")
        local btn = Gtk.Button.new()
        btn.add_css_class("inbox-entry")
        btn.set_tooltip_text(source+" · "+title)
        local row = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
        local recipients = ch.get("recipients", null)
        if (gid == null && ch.get("type", null) == 1 && typeof(recipients)=="array" && recipients.len()) {
            row.append(W.make_avatar(rail.media, recipients[0], 32))
        } else {
            local monogram = W.make_label(rail.media.monogram(gid == null ? title : source), "inbox-kind")
            monogram.set_xalign(0.5)
            monogram.add_css_class("dock-color-" + (rail.media.color_index_for_id(gid == null ? cid : gid) % 5))
            local icon = Gtk.Overlay.new()
            icon.set_child(monogram)
            if (gid != null) {
                local url = rail.media.guild_icon_url(state.guilds[gid],64)
                if (url != null) rail.media.load_texture(url, function(texture) {
                    if (texture == null) return
                    local image = Gtk.Image.new_from_paintable(texture)
                    image.set_pixel_size(32)
                    image.add_css_class("inbox-icon")
                    image.set_overflow(Gtk.Overflow.hidden)
                    icon.set_child(image)
                })
            }
            row.append(icon)
        }
        local labels = Gtk.Box.new(Gtk.Orientation.vertical, 1)
        labels.set_hexpand(true)
        labels.append(W.make_label(gid != null ? "# "+title : title, "user-panel-name", true))
        labels.append(W.make_label(source, "user-panel-sub", true))
        row.append(labels)
        local count = state.get_channel_mentions(cid)
        if (count) {
            local badge = W.make_label(count > 99 ? "99+" : count.tostring(), "badge-mention")
            badge.set_valign(Gtk.Align.center)
            row.append(badge)
        }
        btn.set_child(row)
        local self = this
        btn.connect("clicked", function() {
            if (!available(self.state, cid)) { self.refresh_inbox(); return }
            self.opening_inbox = true
            self.actions.jump_to(gid, cid)
            self.opening_inbox = false
        })
        inbox_list.append(btn)
    }

    function refresh_inbox() {
        update_arrows()
        local rows = page == "inbox" ? unread(state) : null
        local count = rows == null ? unread(state, true) : rows.len()
        buttons.inbox.set_label(count ? "Inbox " + (count > 99 ? "99+" : count.tostring()) : "Inbox")
        if (page != "inbox") return
        inbox_rows = []
        local shown = {}, section = -1
        if (!count) inbox_rows.append({label="All caught up", style="inbox-empty"})
        foreach (item in rows) {
            if (section != item.priority) {
                section = item.priority
                local title = ["MENTIONS", "DIRECT MESSAGES", "UNREAD CHANNELS"][section]
                inbox_rows.append({label=title, style="member-group-title"})
            }
            inbox_rows.append(item)
            shown[item.cid] <- true
        }
        local recent = 0
        for (local i=history.len()-1; i>=0 && recent<8; i--) {
            local cid = history[i]
            if (cid == state.selected_channel_id || cid in shown || !available(state,cid)) continue
            if (!recent) inbox_rows.append({label="RECENTLY OPENED", style="member-group-title"})
            inbox_rows.append({cid=cid})
            shown[cid] <- true
            recent++
        }
        local previous = inbox_limit
        inbox_limit = 0
        W.clear_box(inbox_list)
        _more(max(24, previous))
    }

    function _more(count=24) {
        if (inbox_rows == null) return
        local end = min(inbox_rows.len(), inbox_limit+count)
        while (inbox_limit < end) {
            local item = inbox_rows[inbox_limit++]
            if ("label" in item) inbox_list.append(W.make_label(item.label, item.style))
            else if (available(state, item.cid)) _entry(item.cid)
        }
    }
}

return {Layout=Layout, unread=unread}
