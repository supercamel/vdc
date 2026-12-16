// src/ui/member_list.nut — Right 240px Member Sidebar with Role Grouping & Profile Popover

local Gtk = import("Gtk", "4.0")
local MD  = import("../markdown.nut")
local W   = import("widgets.nut")
local Roster = import("../roster.nut")
local Menu = import("member_menu.nut")

class MemberList {
    state = null
    media = null
    actions = null

    root = null
    list_box = null
    refresh_timer = 0
    refresh_delay = 0
    generation = 0
    menu = null
    menu_guild = null
    adjustment = null
    shown = null
    page_limit = 100
    footer = null
    rendering = false
    cached_more = false

    constructor(app_state, media_cache, app_actions) {
        state = app_state
        media = media_cache
        actions = app_actions

        root = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        root.add_css_class("member-sidebar")
        root.set_size_request(230, -1)
        root.set_hexpand(false)
        root.set_visible(state.show_members)

        local scroll = Gtk.ScrolledWindow.new()
        scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
        scroll.set_min_content_width(230)
        scroll.set_max_content_width(230)
        scroll.set_vexpand(true)
        scroll.set_hexpand(false)

        list_box = Gtk.Box.new(Gtk.Orientation.vertical, 2)
        list_box.set_margin_bottom(12)
        scroll.set_child(list_box)
        root.append(scroll)

        local self = this
        shown = {}
        adjustment = scroll.get_vadjustment()
        adjustment.connect("value-changed", function() {
            if (self.rendering || self.footer == null || !self.footer.get_sensitive()) return
            if (self.adjustment.get_value() > 0 && self.adjustment.get_value() + self.adjustment.get_page_size()
                >= self.adjustment.get_upper() - 240) self._load_more()
        })
        state.bus.on("channel_selected", function(_) {
            self.page_limit = 100
            self.generation++
            if (self.footer != null) self.list_box.remove(self.footer)
            self.footer = null
            self.adjustment.set_value(0)
            self.schedule_refresh(50)
        })
        state.bus.on("ready", function(_) { self.schedule_refresh(60) })
        state.bus.on("guild_selected", function(_) {
            if (self.state.selected_guild_id == null) {
                self.root.set_visible(false)
                self.generation++
            } else {
                self.schedule_refresh(45)
            }
        })
        state.bus.on("members_updated", function(gid) {
            if (gid == self.state.selected_guild_id) self.schedule_refresh(120)
        })
        state.bus.on("presence_updated", function(uid) {
            local gid = self.state.selected_guild_id
            if (gid != null && self.state.show_members && gid in self.state.members && uid in self.state.members[gid]) {
                self.schedule_refresh(400)
            }
        })
        state.bus.on("data_reset", function(_) {
            self.generation++
            self.rendering = false
            self.shown = {}
            self.footer = null
            W.clear_box(self.list_box)
            self.root.set_visible(false)
        })
        state.bus.on("members_toggled", function(vis) {
            if (!vis) self.generation++
            self.root.set_visible(vis && self.state.selected_guild_id != null)
            if (vis && self.state.selected_guild_id != null) self.schedule_refresh(10)
        })
    }

    function schedule_refresh(delay_ms = 40) {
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

    function _activity_text(pres) {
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

    function _open_profile_popover(parent_btn, user, member, gid) {
        W.open_user_profile_popover(parent_btn, user, member, gid, state, media, actions)
    }

    function refresh() {
        if (menu != null && menu.get_visible() && root.get_visible() && state.show_members &&
            state.selected_guild_id == menu_guild) {
            schedule_refresh(300)
            return
        }
        generation++
        rendering = false
        if (footer != null && footer.get_parent() != null) list_box.remove(footer)
        footer = null
        local gid = state.selected_guild_id
        if (gid == null || !state.show_members) {
            root.set_visible(false)
            W.clear_box(list_box)
            shown = {}
            return
        }
        root.set_visible(true)
        local view = Roster.current(state, state.roster) ? state.roster : null
        if (view != null && view.synced) {
            local rows = [], seen = {}
            local counts = view.get("group_counts", {})
            foreach (slot in view.slots) {
                if (typeof(slot) == "table") {
                    local id = slot.id.tostring()
                    local name = state.roles.get(gid, {}).get(id, {}).get("name",id)
                    local count = counts.get(id, slot.get("count", null))
                    local suffix = typeof(count) == "integer" && count >= 0 ? " — " + count : ""
                    rows.append(name.toupper() + suffix)
                } else if (slot != null && !(slot in seen) && gid in state.members && slot in state.members[gid]) {
                    local user = state.get_user(slot)
                    if (user == null) continue
                    seen[slot] <- true
                    rows.append({uid=slot, user=user, member=state.members[gid][slot],
                        pres=state.get_presence(slot), name=state.get_display_name(slot,gid)})
                }
            }
            _render(rows, gid, view)
            return
        }
        _render(_cached(gid), gid, view)
    }

    function _cached(gid) {
        if (!(gid in state.members)) return []
        local g_roles = (gid in state.roles) ? state.roles[gid] : {}
        local groups = {}       // group_key -> { title, order, items = [] }

        foreach (uid, mem in state.members[gid]) {
            local user = ("user" in mem && mem.user != null) ? mem.user : state.get_user(uid)
            if (user == null) continue
            local pres = state.get_presence(uid)
            local is_offline = (pres.status == "offline" || pres.status == "invisible")

            local group_key = is_offline ? "__offline" : "__online"
            local group_title = is_offline ? "OFFLINE" : "ONLINE"
            local group_order = is_offline ? -1000 : 0

            if (!is_offline && "roles" in mem && typeof(mem.roles) == "array") {
                local best_pos = -1
                foreach (rid in mem.roles) {
                    local rk = rid.tostring()
                    if (rk in g_roles) {
                        local r = g_roles[rk]
                        if ("hoist" in r && r.hoist == true) {
                            local pos = ("position" in r && r.position != null) ? r.position : 0
                            if (pos > best_pos) {
                                best_pos = pos
                                group_key = "role_" + rk
                                group_title = r.name.toupper()
                                group_order = pos + 1
                            }
                        }
                    }
                }
            }

            if (!(group_key in groups)) {
                groups[group_key] <- { title = group_title, order = group_order, items = [] }
            }
            local name = state.get_display_name(uid, gid)
            groups[group_key].items.append({ uid = uid, user = user, member = mem, pres = pres, name=name, sort_key=name.tolower() })
        }

        local group_arr = []
        foreach (k, g in groups) group_arr.append(g)
        group_arr.sort(function(a, b) { return b.order <=> a.order })

        local rows = []
        foreach (grp in group_arr) {
            rows.append(grp.title + " — " + grp.items.len())
            grp.items.sort(function(a, b) { return a.sort_key <=> b.sort_key })
            rows.extend(grp.items)
        }
        return rows
    }

    function _load_more() {
        if (footer == null || !footer.get_sensitive()) return
        footer.set_sensitive(false)
        if (cached_more) {
            page_limit += 100
            refresh()
        } else {
            footer.set_label("Loading members…")
            actions.more_members()
        }
    }

    function _render(rows, gid, view) {
        cached_more = (view == null || !view.synced) && rows.len() > page_limit
        if (cached_more) rows.resize(page_limit)
        local pending = view != null && !view.bot && (!view.synced || view.next_page < view.total)
        if (!rows.len() && !pending) rows.append("No members loaded")

        // Reuse existing rows on presence updates and page loads. This preserves
        // scroll position and avoids rebuilding every avatar on each batch.
        local keep = {}
        foreach (i, row in rows) {
            local key = typeof(row) == "string" ? "#" + i : row.uid
            local old = shown.get(key, null)
            if (old == null) continue
            if (typeof(row) == "string") {
                if (old.item == row) keep[key] <- true
            } else if (old.gid == gid && old.item.member == row.member && old.item.name == row.name &&
                       old.item.pres.status == row.pres.status && old.activity == _activity_text(row.pres) &&
                       old.color == state.get_role_color_hex(key,gid)) keep[key] <- true
        }
        rendering = true
        foreach (key, old in clone shown) {
            if (key in keep) continue
            list_box.remove(old.widget)
            delete shown[key]
        }
        local version = generation, self = this, index = 0, previous = null
        W.render_batches(rows, @() self.generation == version && self.state.selected_guild_id == gid,
            function(row) {
                local header = typeof(row) == "string"
                local key = header ? "#" + index : row.uid
                index++
                if (!(key in self.shown)) {
                    local widget = header ? W.make_label(row, "member-group-title", true) : self._member_button(row, gid)
                    self.list_box.insert_child_after(widget, previous)
                    self.shown[key] <- {widget=widget, gid=gid, item=row,
                        activity=header ? "" : self._activity_text(row.pres),
                        color=header ? null : self.state.get_role_color_hex(key,gid)}
                } else if (self.shown[key].previous != previous) {
                    self.list_box.reorder_child_after(self.shown[key].widget, previous)
                }
                self.shown[key].previous <- previous
                previous = self.shown[key].widget
            }, function(more) {
                if (more) return
                self.rendering = false
                if (!self.cached_more && !pending) return
                local label = self.cached_more ? "More members" : view.failed ? "Retry member list" :
                    view.pending != null ? "Loading members…" : "Load more members"
                self.footer = Gtk.Button.new_with_label(label)
                self.footer.add_css_class("flat")
                self.footer.set_sensitive(self.cached_more || view.pending == null)
                self.footer.connect("clicked", function() { self._load_more() })
                self.list_box.append(self.footer)
            })
    }

    function _member_button(item, gid) {
        local self = this
        local btn = Gtk.Button.new()
        btn.add_css_class("member-row")

        local hbox = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        hbox.append(W.make_avatar(media, item.user, 30, item.pres.status))

        local vbox = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        vbox.set_hexpand(true)
        local dname = item.name
        local name_lbl = W.make_label(dname, "user-panel-name", true)
        local role_hex = state.get_role_color_hex(item.uid, gid)
        if (role_hex != null) {
            name_lbl.set_markup("<span foreground=\"" + role_hex + "\">" + MD.escape_markup(dname) + "</span>")
        }
        vbox.append(name_lbl)

        local act = _activity_text(item.pres)
        if (act != "") {
            vbox.append(W.make_label(act, "user-panel-sub", true))
        }
        hbox.append(vbox)
        btn.set_child(hbox)

        local item_copy = item
        local anchor = W.weak_object(btn)
        btn.connect("clicked", function() {
            self._open_profile_popover(anchor(), item_copy.user, item_copy.member, gid)
        })
        local click = Gtk.GestureClick.new()
        click.set_button(3)
        click.connect("pressed", function(n, x, y) {
            if (n != 1) return
            self.menu_guild = gid
            self.menu = Menu.open(anchor(), self.state, self.media, self.actions, gid, item_copy.uid)
            local current = self.menu
            if (current != null) {
                local closed = 0
                closed = current.connect("closed", function() {
                    current.disconnect(closed)
                    if (self.menu == current) self.menu = null
                })
            }
        })
        btn.add_controller(click)
        return btn
    }
}

return {MemberList = MemberList}
