// src/ui/chat_view.nut — Main Chat Area (Header, Feed, Pins, Search Drawer, Typing Bar, Composer)

local Gtk    = import("Gtk", "4.0")
local Gdk    = import("Gdk", "4.0")
local GLib   = import("GLib")
local GifPicker = import("gif_picker.nut")
local Emoji  = import("../emoji.nut")
local MD     = import("../markdown.nut")
local W      = import("widgets.nut")
local MsgRow = import("message_row.nut")
local Selection = import("chat_selection.nut")
local TranslationBar = import("translation_bar.nut")
local Background = import("background.nut")
local PAGE_SIZE = 16

class ChatView {
    state = null
    media = null
    actions = null
    parent_win = null

    root = null
    main_col = null

    // Header widgets
    header = null
    header_icon = null
    header_title = null
    header_topic = null
    edit_ch_btn = null
    pins_btn = null
    search_btn = null
    members_btn = null

    // Message feed widgets
    scroll = null
    background = null
    feed_stack = null
    recent_feeds = null
    msg_box = null
    feed_generation = 0
    feed_channel = null
    feed_messages = null
    feed_bodies = null
    selection = null
    feed_first = 0
    feed_busy = false
    prepend_height = null
    pin_bottom = false
    follow_latest = true
    restoring_draft = false
    load_older_btn = null
    typing_lbl = null

    // Composer widgets
    banner_box = null
    banner_lbl = null
    suggestions = null
    candidates = null
    completion_start = -1
    selected_candidate = 0
    enter_completes = false
    attach_bar = null
    text_view = null
    text_buf = null
    translate_btn = null
    send_btn = null
    gif_btn = null
    gif_pop = null
    emoji_btn = null
    last_typing_sent_us = 0

    // Search drawer
    search_drawer = null
    search_entry = null
    search_results_box = null

    constructor(app_state, media_cache, app_actions, win) {
        state = app_state
        media = media_cache
        actions = app_actions
        parent_win = win

        root = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
        root.set_hexpand(true)
        root.set_vexpand(true)

        main_col = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        main_col.add_css_class("chat-area")
        main_col.set_hexpand(true)
        main_col.set_vexpand(true)
        root.append(main_col)

        _build_header()
        _build_feed()
        _build_composer()
        _build_search_drawer()

        local self = this
        local dismiss_tools = function(_) {
            if (self.gif_pop!=null) self.gif_pop.popdown()
            TranslationBar.close(self.suggestions)
        }
        state.bus.on("data_reset", dismiss_tools)
        state.bus.on("channel_selected", function(_) { dismiss_tools(null); self.refresh_all(true) })
        state.bus.on("permissions_updated", function(gid) {
            if (gid == self.state.selected_guild_id) self.refresh_header()
        })
        state.bus.on("guilds_updated", function(gid) {
            if (gid == self.state.selected_guild_id) self.refresh_header()
        })
        state.bus.on("channels_updated", function(d) {
            if (d == null || ("id" in d && d.id.tostring() == self.state.selected_channel_id)) self.refresh_header()
        })
        state.bus.on("messages_reloaded", function(cid) {
            if (cid == self.state.selected_channel_id) self.refresh_messages(self.follow_latest, true)
            else self._forget_feed(cid)
        })
        state.bus.on("messages_prepended", function(cid) {
            if (cid != self.feed_channel) return self._forget_feed(cid)
            local msgs = self.state.messages[cid]
            self.feed_first += msgs.len() - self.feed_messages.len()
            self.feed_messages = clone msgs
            self._show_older()
        })
        state.bus.on("message_created", function(msg) {
            if (msg != null && "channel_id" in msg && msg.channel_id.tostring() == self.state.selected_channel_id) {
                local author = msg.get("author", null)
                local mine = self.state.me != null && author != null &&
                    author.id.tostring() == self.state.me.id.tostring()
                self.refresh_messages(mine || self.follow_latest, true)
            }
        })
        foreach (event in ["message_updated", "message_deleted"]) {
            state.bus.on(event, function(msg) {
                if (msg == null || !("channel_id" in msg)) return
                if (msg.channel_id.tostring() == self.state.selected_channel_id) self.refresh_messages(self.follow_latest)
                else self._forget_feed(msg.channel_id.tostring())
            })
        }
        state.bus.on("typing_updated", function(cid) {
            if (cid == self.state.selected_channel_id) self.refresh_typing()
        })
        state.bus.on("composer_state_changed", function(_) { self.refresh_composer_banner() })
        state.bus.on("member_display_changed", function(gid) {
            self._forget_feed(null)
            if (gid == self.state.selected_guild_id) self.refresh_messages(false)
        })
        foreach (event in ["theme_changed", "data_reset", "relationship_visibility_changed"]) {
            state.bus.on(event, function(_) {
                self._forget_feed(null)
                self.feed_messages = null
                self.refresh_messages(false)
            })
        }

        // Periodic timer to expire typing indicators cleanly
        sqgi.timeout_add(3000, function() {
            self.refresh_typing()
            return true
        })
    }

    function _build_header() {
        local hdr = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        header = hdr
        hdr.add_css_class("chat-header")
        hdr.set_vexpand(false)

        header_icon = Gtk.Label.new("#")
        header_icon.add_css_class("chat-header-title")
        hdr.append(header_icon)

        header_title = W.make_label("Select a channel", "chat-header-title", true)
        header_title.set_single_line_mode(true)
        hdr.append(header_title)

        header_topic = W.make_label("", "chat-header-topic", true)
        header_topic.set_single_line_mode(true)
        header_topic.set_hexpand(true)
        header_topic.set_margin_start(8)
        hdr.append(header_topic)

        local self = this

        edit_ch_btn = Gtk.Button.new_with_label("⚙")
        edit_ch_btn.add_css_class("icon-btn")
        edit_ch_btn.set_tooltip_text("Edit Channel")
        edit_ch_btn.set_visible(false)
        edit_ch_btn.connect("clicked", function() {
            if (self.state.selected_channel_id != null) {
                self.actions.open_edit_channel(self.state.selected_channel_id)
            }
        })
        hdr.append(edit_ch_btn)

        pins_btn = Gtk.Button.new_with_label("📌")
        pins_btn.add_css_class("icon-btn")
        pins_btn.set_tooltip_text("Pinned Messages")
        pins_btn.connect("clicked", function() { self._open_pins_popover() })
        hdr.append(pins_btn)

        search_btn = Gtk.Button.new_with_label("🔍")
        search_btn.add_css_class("icon-btn")
        search_btn.set_tooltip_text("Search Messages (Ctrl+F)")
        search_btn.connect("clicked", function() { self.toggle_search() })
        hdr.append(search_btn)

        members_btn = Gtk.Button.new_with_label("👥")
        members_btn.add_css_class("icon-btn")
        members_btn.set_tooltip_text("Toggle Member List")
        if (state.show_members) members_btn.add_css_class("active")
        members_btn.connect("clicked", function() {
            self.actions.toggle_members()
            if (self.state.show_members) self.members_btn.add_css_class("active")
            else self.members_btn.remove_css_class("active")
        })
        hdr.append(members_btn)

        main_col.append(hdr)
    }

    function _build_feed() {
        scroll = Gtk.ScrolledWindow.new()
        scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
        scroll.set_hexpand(true)
        scroll.set_min_content_height(260)

        local feed_wrap = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        feed_wrap.set_margin_top(12)
        feed_wrap.set_margin_bottom(12)
        feed_wrap.set_vexpand(true)
        feed_wrap.set_valign(Gtk.Align.end)

        local self = this
        load_older_btn = Gtk.Button.new_with_label("⬆ Load Older Messages")
        load_older_btn.add_css_class("secondary-btn")
        load_older_btn.set_halign(Gtk.Align.center)
        load_older_btn.set_margin_bottom(10)
        load_older_btn.set_visible(false)
        load_older_btn.connect("clicked", function() {
            if (self.feed_busy) return
            if (self.feed_first > 0) self._show_older()
            else self.actions.load_older_messages()
        })
        feed_wrap.append(load_older_btn)

        recent_feeds = []
        feed_stack = Gtk.Stack.new()
        feed_stack.set_vhomogeneous(false)
        feed_stack.set_hhomogeneous(false)
        msg_box = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        feed_stack.add_child(msg_box)
        feed_wrap.append(feed_stack)

        scroll.set_child(feed_wrap)
        feed_bodies = {}
        selection = Selection.ChatSelection(this)
        local allocating = false
        scroll.get_vadjustment().connect("changed", function() {
            // Embeds and images may expand well after the initial render.
            local adj = self.scroll.get_vadjustment()
            local before = adj.get_value()
            if (self.follow_latest) self._scroll_to_end()
            else if (self.prepend_height != null) {
                local delta = adj.get_upper() - self.prepend_height
                self.prepend_height = adj.get_upper()
                // The replacement header can briefly be shorter between batches.
                if (delta != 0) adj.set_value(adj.get_value() + delta)
            }
            // GTK can already have placed the child at the old offset during
            // this allocation. Apply the new position on the next layout pass.
            if (!allocating && before != adj.get_value()) {
                allocating = true
                sqgi.timeout_add(1, function() {
                    allocating = false
                    if (self.scroll.get_mapped()) self.scroll.get_child().queue_allocate()
                    return false
                })
            }
        })
        scroll.get_vadjustment().connect("value-changed", function() {
            if (self.pin_bottom || self.feed_busy || self.prepend_height != null) return
            local adj = self.scroll.get_vadjustment()
            self.follow_latest = adj.get_upper() - adj.get_page_size() - adj.get_value() <= 4
            if (!self.follow_latest && self.feed_first > 0 && adj.get_value() < 80) self._show_older()
        })
        background = Background.layers(state.config.get("chat_background", null))
        // GtkOverlay only inherits expansion from its main child (the image).
        background.root.set_vexpand(true)
        background.root.add_overlay(scroll)
        background.root.set_measure_overlay(scroll, true)
        main_col.append(background.root)

        typing_lbl = W.make_label("", "typing-bar", true)
        typing_lbl.set_single_line_mode(true)
        typing_lbl.set_vexpand(false)
        main_col.append(typing_lbl)
    }

    function _build_composer() {
        local wrap = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        wrap.add_css_class("composer-wrap")
        wrap.set_vexpand(false)

        // Reply / Edit banner
        banner_box = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        banner_box.add_css_class("composer-banner")
        banner_box.set_visible(false)

        banner_lbl = W.make_label("", null, true)
        banner_lbl.set_hexpand(true)
        banner_box.append(banner_lbl)

        local self = this
        local cancel_banner = Gtk.Button.new_with_label("✕")
        cancel_banner.add_css_class("icon-btn")
        cancel_banner.connect("clicked", function() {
            self.actions.cancel_reply_or_edit()
        })
        banner_box.append(cancel_banner)
        wrap.append(banner_box)

        // Pending file attachments bar
        attach_bar = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        attach_bar.set_margin_bottom(4)
        attach_bar.set_visible(false)
        wrap.append(attach_bar)

        // Keep keyboard focus in the editor while browsing mentions or emoji.
        suggestions = Gtk.Box.new(Gtk.Orientation.horizontal, 4)
        suggestions.add_css_class("composer-banner")
        suggestions.set_visible(false)
        candidates = []
        wrap.append(suggestions)

        // Main input row
        local input_row = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        input_row.add_css_class("composer-box")

        local attach_btn = Gtk.Button.new_with_label("＋")
        attach_btn.add_css_class("icon-btn")
        attach_btn.set_valign(Gtk.Align.center)
        attach_btn.set_tooltip_text("Attach File")
        attach_btn.connect("clicked", function() {
            self._pick_attachment()
        })
        input_row.append(attach_btn)

        local tv_scroll = Gtk.ScrolledWindow.new()
        tv_scroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
        tv_scroll.set_min_content_height(36)
        tv_scroll.set_max_content_height(120)
        tv_scroll.set_propagate_natural_height(true)
        tv_scroll.set_hexpand(true)

        text_view = Gtk.TextView.new()
        text_view.add_css_class("composer-textview")
        text_view.set_wrap_mode(Gtk.WrapMode.word_char)
        text_view.set_accepts_tab(false)
        text_view.set_top_margin(8)
        text_view.set_bottom_margin(8)
        text_buf = text_view.get_buffer()

        // Key controller: Enter sends, Shift+Enter inserts newline, Up edits last message
        // Note: SQGI GObject signal handlers omit the emitter arg
        local key_ctrl = Gtk.EventControllerKey.new()
        key_ctrl.set_propagation_phase(Gtk.PropagationPhase.capture)
        key_ctrl.connect("key-pressed", function(keyval, keycode, mods) {
            local shift = (mods & Gdk.ModifierType.shift_mask) != 0
            if ((!shift || keyval == Gdk.KEY_colon) && self._suggestion_key(keyval)) return true
            if ((keyval == Gdk.KEY_Return || keyval == Gdk.KEY_KP_Enter) && !shift) {
                self._submit_composer()
                return true
            }
            if (keyval == Gdk.KEY_Up && self._get_composer_text() == "") {
                self.actions.edit_last_own_message()
                return true
            }
            if (keyval == Gdk.KEY_Escape) {
                if (TranslationBar.close(self.suggestions)) return true
                self.actions.cancel_reply_or_edit()
                return true
            }
            return false
        })
        text_view.add_controller(key_ctrl)

        text_buf.connect("notify::cursor-position", function(_) { self._update_suggestions() })

        // Trigger typing indicator and save the draft.
        text_buf.connect("changed", function() {
            TranslationBar.close(self.suggestions)
            local cur_text = self._get_composer_text()
            self.translate_btn.set_visible(self.state.selected_channel_id != null && strip(cur_text) != "")
            if (self.restoring_draft || self.state.selected_channel_id == null) return
            if (self.state.storage != null && self.state.editing_message == null) {
                self.state.storage.save_draft(self.state.selected_channel_id, cur_text)
            }
            if (cur_text.len() == 0) return
            local now = GLib.get_monotonic_time()
            if (now - self.last_typing_sent_us > 6000000) {
                self.last_typing_sent_us = now
                self.actions.send_typing()
            }
        })

        tv_scroll.set_child(text_view)
        input_row.append(tv_scroll)

        translate_btn = Gtk.Button.new_with_label("🌐")
        translate_btn.add_css_class("icon-btn")
        translate_btn.set_valign(Gtk.Align.center)
        translate_btn.set_tooltip_text("Translate draft")
        translate_btn.set_visible(false)
        translate_btn.connect("clicked", function() {
            self._hide_suggestions()
            local cid = self.state.selected_channel_id, edit = self.state.editing_message
            local read = function() {
                if (self.state.selected_channel_id != cid || self.state.editing_message != edit) return null
                return self._get_composer_text()
            }
            TranslationBar.toggle(self.suggestions, self.state.config, self.actions, read, function(text) {
                // One undo restores the original draft. Use the normal change
                // handler for storage and leave replies and attachments alone.
                local buf = self.text_buf
                buf.begin_user_action()
                buf["delete"](buf.get_start_iter(), buf.get_end_iter())
                buf.insert_at_cursor(text, -1)
                buf.end_user_action()
                self.text_view.grab_focus()
            }, function(busy) {
                self.send_btn.set_sensitive(!busy)
            })
        })
        input_row.append(translate_btn)

        gif_btn = Gtk.Button.new_with_label("GIF")
        gif_btn.add_css_class("icon-btn")
        gif_btn.set_tooltip_text("Search GIFs")
        gif_btn.set_valign(Gtk.Align.center)
        gif_btn.connect("clicked",function() {
            local cid=self.state.selected_channel_id
            if (cid==null || self.gif_pop!=null) return
            self._hide_suggestions()
            local draft=self._get_composer_text()!="" || self.state.editing_message!=null || self.state.pending_files.len()>0
            self.gif_pop=GifPicker.open(self.gif_btn,self.state,self.media,self.actions,function(url) {
                if (cid!=self.state.selected_channel_id) return
                if (draft || self._get_composer_text()!="" || self.state.pending_files.len() || self.state.editing_message!=null) {
                    self.text_buf.insert_at_cursor((self._get_composer_text()=="" ? "" : " ")+url+" ",-1)
                } else self.actions.submit_message(url)
                self.text_view.grab_focus()
            },draft)
            self.gif_pop.connect("closed",function() { self.gif_pop=null })
        })
        input_row.append(gif_btn)

        emoji_btn = Gtk.Button.new_with_label("😀")
        emoji_btn.add_css_class("icon-btn")
        emoji_btn.set_valign(Gtk.Align.center)
        emoji_btn.set_tooltip_text("Insert Emoji")
        emoji_btn.connect("clicked", function() {
            local pop = W.make_emoji_popover(self.emoji_btn, function(em) {
                self.text_buf.insert_at_cursor(em, -1)
                self.text_view.grab_focus()
            })
            pop.popup()
        })
        input_row.append(emoji_btn)

        send_btn = Gtk.Button.new_with_label("Send")
        send_btn.add_css_class("primary-btn")
        send_btn.set_valign(Gtk.Align.center)
        send_btn.connect("clicked", function() { self._submit_composer() })
        input_row.append(send_btn)

        wrap.append(input_row)
        main_col.append(wrap)
    }

    function _build_search_drawer() {
        search_drawer = Gtk.Box.new(Gtk.Orientation.vertical, 8)
        search_drawer.add_css_class("search-drawer")
        search_drawer.set_size_request(300, -1)
        search_drawer.set_visible(false)

        local top = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        top.append(W.make_label("Search Messages", "guild-title", true))
        local close_btn = Gtk.Button.new_with_label("✕")
        close_btn.add_css_class("icon-btn")
        close_btn.set_halign(Gtk.Align.end)
        close_btn.set_hexpand(true)
        local self = this
        close_btn.connect("clicked", function() { self.toggle_search(false) })
        top.append(close_btn)
        search_drawer.append(top)

        search_entry = Gtk.SearchEntry.new()
        search_entry.set_placeholder_text("Search in channel or server...")
        search_entry.connect("activate", function() {
            self._run_search(self.search_entry.get_text())
        })
        search_drawer.append(search_entry)

        local sscroll = Gtk.ScrolledWindow.new()
        sscroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
        sscroll.set_vexpand(true)

        search_results_box = Gtk.Box.new(Gtk.Orientation.vertical, 6)
        sscroll.set_child(search_results_box)
        search_drawer.append(sscroll)

        root.append(search_drawer)
    }

    function toggle_search(force_state = null) {
        local next = (force_state != null) ? force_state : !search_drawer.get_visible()
        search_drawer.set_visible(next)
        if (next) {
            search_btn.add_css_class("active")
            search_entry.grab_focus()
        } else {
            search_btn.remove_css_class("active")
        }
    }

    function _run_search(query) {
        W.clear_box(search_results_box)
        if (query == null || query.len() == 0) return
        local q_low = query.tolower()
        local cid = state.selected_channel_id
        local results = []
        local seen_ids = {}

        // First query full SQLite local cache (if available and in live mode)
        if (state.storage != null && state.mode == "connected") {
            local db_rows = state.storage.search_messages(query, state.selected_guild_id, cid, 40)
            foreach (m in db_rows) {
                if (m != null && "id" in m) {
                    local mid = m.id.tostring()
                    if (!(mid in seen_ids)) {
                        seen_ids[mid] <- true
                        results.append(m)
                    }
                }
            }
        }

        // Also search in-memory messages (covers demo mode and freshly received messages)
        local target_cids = []
        if (state.selected_guild_id != null && state.selected_guild_id in state.guild_channels) {
            target_cids = state.guild_channels[state.selected_guild_id]
        } else if (cid != null) {
            target_cids = [cid]
        }

        foreach (tcid in target_cids) {
            if (tcid in state.messages) {
                foreach (m in state.messages[tcid]) {
                    local c = ("content" in m && m.content != null) ? m.content : ""
                    if (c.tolower().find(q_low) != null) {
                        local mid = ("id" in m) ? m.id.tostring() : ""
                        if (!(mid in seen_ids)) {
                            seen_ids[mid] <- true
                            results.append(m)
                        }
                    }
                }
            }
        }

        local self = this
        local render_results = function(items) {
            W.clear_box(self.search_results_box)
            if (items.len() == 0) {
                self.search_results_box.append(W.make_label("No matches found.", "chat-header-topic"))
                return
            }
            for (local i = items.len() - 1; i >= 0; i--) {
                local m = items[i]
                local card = Gtk.Box.new(Gtk.Orientation.vertical, 3)
                card.add_css_class("search-result-card")

                local aname = ("author" in m && m.author != null) ? self.state.get_display_name(m.author.id, self.state.selected_guild_id) : "Unknown"
                local hdr = W.make_label(aname + " • " + MD.format_timestamp(("timestamp" in m) ? m.timestamp : ""), "msg-time", true)
                card.append(hdr)

                local txt = ("content" in m && m.content != null) ? m.content : ""
                txt = W.preview_text(txt, 140)
                local body = W.make_label(txt, "msg-body", false)
                body.set_wrap(true)
                card.append(body)

                local jump_btn = Gtk.Button.new_with_label("Jump to Channel")
                jump_btn.add_css_class("msg-action-btn")
                jump_btn.set_halign(Gtk.Align.end)
                local mcid = m.channel_id.tostring()
                jump_btn.connect("clicked", function() {
                    self.actions.open_channel(mcid)
                })
                card.append(jump_btn)
                self.search_results_box.append(card)
            }
        }

        render_results(results)

        // Also query Discord's remote guild search API for older uncached messages
        if (state.selected_guild_id != null) {
            actions.search_remote(state.selected_guild_id, query, function(remote_hits) {
                if (remote_hits == null || remote_hits.len() == 0) return
                foreach (m in remote_hits) {
                    local mid = ("id" in m) ? m.id.tostring() : ""
                    if (mid != "" && !(mid in seen_ids)) {
                        seen_ids[mid] <- true
                        results.append(m)
                    }
                }
                render_results(results)
            })
        }
    }

    function _open_pins_popover() {
        local cid = state.selected_channel_id
        if (cid == null) return
        local pop = Gtk.Popover.new()
        local box = Gtk.Box.new(Gtk.Orientation.vertical, 8)
        box.set_size_request(340, 320)
        box.set_margin_top(8)
        box.set_margin_bottom(8)
        box.set_margin_start(8)
        box.set_margin_end(8)

        box.append(W.make_label("📌 Pinned Messages", "guild-title"))

        local pscroll = Gtk.ScrolledWindow.new()
        pscroll.set_policy(Gtk.PolicyType.never, Gtk.PolicyType.automatic)
        pscroll.set_vexpand(true)
        local pbox = Gtk.Box.new(Gtk.Orientation.vertical, 6)
        pbox.append(W.make_label("Loading pins...", "chat-header-topic"))
        pscroll.set_child(pbox)
        box.append(pscroll)

        pop.set_child(box)
        W.attach_popover(pop, pins_btn)
        pop.popup()

        local self = this
        actions.fetch_pins(cid, function(pin_list) {
            W.clear_box(pbox)
            if (pin_list == null || pin_list.len() == 0) {
                pbox.append(W.make_label("No pinned messages in this channel.", "chat-header-topic"))
                return
            }
            foreach (m in pin_list) {
                local card = Gtk.Box.new(Gtk.Orientation.vertical, 3)
                card.add_css_class("search-result-card")
                local aname = ("author" in m && m.author != null) ? self.state.get_display_name(m.author.id, self.state.selected_guild_id) : "Unknown"
                card.append(W.make_label(aname + " • " + MD.format_timestamp(("timestamp" in m) ? m.timestamp : ""), "msg-time"))
                local body = W.make_label(("content" in m && m.content != null) ? m.content : "[Attachment]", "msg-body")
                body.set_wrap(true)
                card.append(body)
                pbox.append(card)
            }
        })
    }

    function _pick_attachment() {
        local dlg = Gtk.FileDialog.new()
        dlg.set_title("Attach File")
        local self = this
        dlg.open(self.parent_win, null, function(source, result) {
            try {
                local file = dlg.open_finish(result)
                if (file != null) {
                    local path = file.get_path()
                    if (path != null && path != "") {
                        self.state.pending_files.append(path)
                        self.refresh_composer_banner()
                    }
                }
            } catch (e) {}
        })
    }

    function _get_composer_text() {
        local start_iter = text_buf.get_start_iter()
        local end_iter = text_buf.get_end_iter()
        return text_buf.get_text(start_iter, end_iter, false)
    }

    function set_composer_text(text) {
        text_buf.set_text(text != null ? text : "", -1)
        text_view.grab_focus()
    }

    function _hide_suggestions() {
        suggestions.set_visible(false)
        W.clear_box(suggestions)
        candidates = []
        completion_start = -1
        selected_candidate = 0
    }

    function _update_suggestions() {
        if (completion_start >= 0) _hide_suggestions()
        if (restoring_draft || state.selected_channel_id == null || text_buf.get_has_selection()) return

        local cursor = text_buf.get_iter_at_mark(text_buf.get_insert())
        local prefix = text_buf.get_text(text_buf.get_start_iter(), cursor, false)
        local start = prefix.len()
        while (start > 0 && prefix[start-1] > 32 && prefix[start-1] != '(') start--
        if (start == prefix.len()) return
        local emoji = prefix[start] == ':'
        if (!emoji && prefix[start] != '@') return
        local query = prefix.slice(start + 1)
        if (emoji) {
            // Leave code, URLs, times and completed shortcodes alone.
            foreach (c in query) {
                if (!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
                      c == '_' || c == '+' || c == '-')) return
            }
            local in_code = false
            for (local i = 0; i < start; i++) if (prefix[i] == '`') in_code = !in_code
            if (in_code) return
            candidates = Emoji.search(query, state)
        } else {
            candidates = state.get_mention_candidates(query, state.selected_guild_id, state.selected_channel_id)
            if (candidates.len() > 6) candidates.resize(6)
        }
        if (candidates.len() == 0) return

        // TextBuffer offsets count characters, Squirrel string indices count bytes.
        completion_start = GLib.utf8_strlen(prefix.slice(0, start), -1)
        // Enter still sends standalone emoticons like :D and :p.
        enter_completes = emoji && !MD.is_emoticon(prefix.slice(start))
        suggestions.set_orientation(emoji ? Gtk.Orientation.vertical : Gtk.Orientation.horizontal)
        local self = this
        foreach (index, item in candidates) {
            local btn = Gtk.Button.new()
            btn.add_css_class("reaction-pill")
            btn.set_focus_on_click(false)
            local hbox = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
            if (emoji) {
                if (item.id == null) {
                    hbox.append(W.make_label(item.insert_text))
                } else {
                    local icon = Gtk.Image.new_from_icon_name("face-smile-symbolic")
                    icon.set_pixel_size(20)
                    hbox.append(icon)
                    media.load_texture(media.emoji_url(item.id), function(tex) {
                        if (tex != null) icon.set_from_paintable(tex)
                    })
                }
                hbox.append(W.make_label(":" + item.display + ":", null, true))
            } else {
                if (item.kind == "user" && "user" in item)
                    hbox.append(W.make_avatar(media, item.user, 18, null))
                hbox.append(W.make_label("@" + item.display, null, true))
            }
            btn.set_child(hbox)
            if (index == 0) btn.add_css_class("reacted")
            local choice = item
            btn.connect("clicked", function() { self._complete(choice) })
            suggestions.append(btn)
        }
        suggestions.set_visible(true)
    }

    function _suggestion_key(keyval) {
        if (!suggestions.get_visible() || candidates.len() == 0) return false
        if (keyval == Gdk.KEY_Escape) { _hide_suggestions(); return true }
        if (keyval == Gdk.KEY_colon && candidates[0].kind == "emoji") {
            // A closing colon only completes an exact shortcode.
            local query = text_buf.get_text(text_buf.get_iter_at_offset(completion_start + 1),
                                           text_buf.get_iter_at_mark(text_buf.get_insert()), false)
            if (query.tolower() != candidates[0].display.tolower()) return false
            _complete(candidates[0])
            return true
        }
        if (keyval == Gdk.KEY_Up || keyval == Gdk.KEY_Down) {
            enter_completes = candidates[0].kind == "emoji"
            local delta = keyval == Gdk.KEY_Up ? -1 : 1
            selected_candidate = (selected_candidate + delta + candidates.len()) % candidates.len()
            local btn = suggestions.get_first_child()
            foreach (i, item in candidates) {
                if (i == selected_candidate) btn.add_css_class("reacted")
                else btn.remove_css_class("reacted")
                btn = btn.get_next_sibling()
            }
            return true
        }
        local item = candidates[selected_candidate]
        if (keyval == Gdk.KEY_Tab || (enter_completes &&
            (keyval == Gdk.KEY_Return || keyval == Gdk.KEY_KP_Enter))) {
            _complete(item)
            return true
        }
        return false
    }

    function _complete(item) {
        if (completion_start < 0) return
        local start = text_buf.get_iter_at_offset(completion_start)
        local cursor = text_buf.get_iter_at_mark(text_buf.get_insert())
        local space = cursor.is_end() ? " " : ""
        _hide_suggestions()
        text_buf.begin_user_action()
        text_buf["delete"](start, cursor)
        text_buf.insert_at_cursor(item.insert_text + space, -1)
        text_buf.end_user_action()
        text_view.grab_focus()
    }

    function _submit_composer() {
        if (!send_btn.get_sensitive()) return
        local content = _get_composer_text()
        // Trim trailing whitespace-only submissions unless files are attached
        local trimmed = strip(content)
        if (trimmed.len() == 0 && state.pending_files.len() == 0) return

        // Convert @username / @role / #channel into real Discord <@id> / <@&id> / <#id> pings
        local resolved = state.resolve_outgoing_mentions(trimmed, state.selected_guild_id, state.selected_channel_id)

        _hide_suggestions()
        text_buf.set_text("", -1)
        if (state.storage != null && state.selected_channel_id != null) {
            state.storage.save_draft(state.selected_channel_id, "")
        }
        actions.submit_message(MD.convert_emoticons(Emoji.expand(resolved, state, state.selected_guild_id)))
    }

    function refresh_composer_banner() {
        if (state.editing_message != null) {
            banner_lbl.set_label("✎ Editing message — press Escape to cancel")
            banner_box.set_visible(true)
        } else if (state.replying_to != null) {
            local aname = ("author" in state.replying_to && state.replying_to.author != null)
                ? state.get_display_name(state.replying_to.author.id, state.selected_guild_id)
                : "user"
            banner_lbl.set_label("↩ Replying to @" + aname)
            banner_box.set_visible(true)
        } else {
            banner_box.set_visible(false)
        }

        W.clear_box(attach_bar)
        if (state.pending_files.len() > 0) {
            attach_bar.set_visible(true)
            local self = this
            foreach (idx, fp in state.pending_files) {
                local parts = split(fp, "/")
                local fname = parts.len() > 0 ? parts[parts.len() - 1] : fp
                local chip = Gtk.Button.new_with_label("📎 " + fname + "  ✕")
                chip.add_css_class("reaction-pill")
                local idx_copy = idx
                chip.connect("clicked", function() {
                    if (idx_copy < self.state.pending_files.len()) {
                        self.state.pending_files.remove(idx_copy)
                        self.refresh_composer_banner()
                    }
                })
                attach_bar.append(chip)
            }
        } else {
            attach_bar.set_visible(false)
        }
    }

    function refresh_typing() {
        local cid = state.selected_channel_id
        if (cid == null) {
            typing_lbl.set_label("")
            return
        }
        local uids = state.get_typing_users(cid)
        if (uids.len() == 0) {
            typing_lbl.set_label("")
            return
        }
        local names = []
        foreach (uid in uids) {
            names.append(state.get_display_name(uid, state.selected_guild_id))
        }
        if (names.len() == 1) typing_lbl.set_label("••• " + names[0] + " is typing...")
        else if (names.len() == 2) typing_lbl.set_label("••• " + names[0] + " and " + names[1] + " are typing...")
        else typing_lbl.set_label("••• Several people are typing...")
    }

    function refresh_header() {
        local cid = state.selected_channel_id
        if (cid != null && cid in state.channels) {
            local ch = state.channels[cid]
            local ctype = ("type" in ch && ch.type != null) ? ch.type : 0
            header_icon.set_label((ctype == 1 || ctype == 3) ? "@" : (ctype == 5 ? "📢" : "#"))
            header_title.set_label(state.get_channel_display_name(ch))
            local raw_topic = ("topic" in ch && ch.topic != null) ? ch.topic : ""
            // Flatten multi-line Discord channel topics so header height stays single-line
            local flat_topic = ""
            if (raw_topic.len() > 0) {
                local lines = split(raw_topic, "\r\n")
                foreach (idx, ln in lines) {
                    if (idx > 0) flat_topic += "  •  "
                    flat_topic += ln
                }
            }
            header_topic.set_label(flat_topic)
            header_topic.set_tooltip_text(raw_topic)
            local can_edit = "guild_id" in ch && ch.guild_id != null &&
                ch.guild_id.tostring() == state.selected_guild_id && state.can_manage_channels(state.selected_guild_id, ch)
            edit_ch_btn.set_visible(can_edit)
        } else {
            header_icon.set_label("#")
            header_title.set_label("No channel selected")
            header_topic.set_label("")
            edit_ch_btn.set_visible(false)
        }
    }

    function refresh_all(scroll_to_bottom = true) {
        gif_btn.set_sensitive(state.selected_channel_id != null)
        translate_btn.set_visible(state.selected_channel_id != null && strip(_get_composer_text()) != "")
        _hide_suggestions()
        local cid = state.selected_channel_id
        refresh_header()
        refresh_composer_banner()
        if (state.storage != null && cid != null && state.editing_message == null) {
            local draft = state.storage.get_draft(cid)
            if (_get_composer_text() != draft) {
                restoring_draft = true
                text_buf.set_text(draft, -1)
                restoring_draft = false
            }
        }
        refresh_typing()
        refresh_messages(scroll_to_bottom, true)
    }

    function _scroll_to_end() {
        local adj = scroll.get_vadjustment()
        adj.set_value(adj.get_upper() - adj.get_page_size())
    }

    function _date_row(ts) {
        local row = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        row.set_margin_top(14)
        row.set_margin_bottom(6)
        row.set_margin_start(16)
        row.set_margin_end(16)
        for (local side = 0; side < 2; side++) {
            local line = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
            line.add_css_class("date-divider-line")
            line.set_hexpand(true)
            line.set_valign(Gtk.Align.center)
            row.append(line)
            if (side == 0) row.append(W.make_label(MD.format_date_divider(ts), "date-divider-label"))
        }
        return row
    }

    function _render_row(msgs, index, prepend, first) {
        local m = msgs[index]
        local prev = index > first ? msgs[index-1] : null
        local ts = m.get("timestamp", null)
        local prior = prev != null ? prev.get("timestamp", null) : null
        local date = MD.get_date_key(ts)
        local divider = date != "" && date != MD.get_date_key(prior)
        local grouped = prev != null && !divider && m.get("referenced_message", null) == null &&
            m.get("author", null) != null && prev.get("author", null) != null &&
            m.author.get("id", null) == prev.author.get("id", null) &&
            MD.get_unix_seconds(ts) - MD.get_unix_seconds(prior) < 300
        local row = MsgRow.build_message_row(m, grouped, state, media, actions, parent_win, feed_bodies)
        if (prepend) msg_box.prepend(row)
        if (divider) {
            if (prepend) msg_box.prepend(_date_row(ts))
            else msg_box.append(_date_row(ts))
        }
        if (!prepend) msg_box.append(row)
    }

    // The SQLite preview and the REST page can have different lengths.
    // Match only rendered rows, allowing a few newer messages at the end.
    function _reuse_index(msgs) {
        if (feed_messages == null || feed_messages.len() == 0) return null
        local end = msgs.len()
        while (end > 0 && msgs[end-1].id != feed_messages.top().id) {
            if (msgs.len() - end >= PAGE_SIZE) return null
            end--
        }
        local offset = end - feed_messages.len()
        if (feed_first + offset < 0) return null
        for (local i = feed_first; i < feed_messages.len(); i++) {
            local old = feed_messages[i], fresh = msgs[i + offset]
            if (old == fresh) continue
            if (old.id != fresh.id || sqgi.json.stringify(old) != sqgi.json.stringify(fresh)) return null
        }
        return end
    }

    function _forget_feed(cid) {
        for (local i = recent_feeds.len() - 1; i >= 0; i--) {
            if (cid == null || recent_feeds[i].cid == cid) {
                feed_stack.remove(recent_feeds.remove(i).box)
            }
        }
    }

    // Retain a few completed chats. Never keep a partial batch or a long
    // scrollback alive just because the user once visited that channel.
    function _switch_feed(cid) {
        selection.clear()
        feed_generation++
        pin_bottom = true
        prepend_height = null
        local old = msg_box
        local keep = feed_channel != null && !feed_busy && feed_messages != null &&
            feed_messages.len() > 0 && feed_messages.len() - feed_first <= 64
        local cached = null
        foreach (i, entry in recent_feeds) {
            if (entry.cid == cid) {
                cached = recent_feeds.remove(i)
                break
            }
        }
        if (keep) {
            recent_feeds.append({cid=feed_channel, box=old, messages=feed_messages, first=feed_first, bodies=feed_bodies})
            if (recent_feeds.len() > 3) feed_stack.remove(recent_feeds.remove(0).box)
        }
        feed_channel = cid
        feed_busy = false
        feed_first = cached != null ? cached.first : 0
        feed_messages = cached != null ? cached.messages : null
        feed_bodies = cached != null ? cached.bodies : {}
        msg_box = cached != null ? cached.box : Gtk.Box.new(Gtk.Orientation.vertical, 0)
        if (cached == null) feed_stack.add_child(msg_box)
        feed_stack.set_visible_child(msg_box)
        if (!keep) feed_stack.remove(old)
    }

    function _finish_scroll() {
        local self = this
        local generation = feed_generation
        // Keep the anchor through GTK's allocation of the last batch, even
        // when drawing a frame takes longer than a fixed timeout.
        local clock = scroll.get_frame_clock()
        local handler = 0, fallback = 0
        local finish = function() {
            if (handler) clock.disconnect(handler)
            if (fallback) sqgi.source_remove(fallback)
            if (self.feed_generation == generation) {
                if (self.pin_bottom) self._scroll_to_end()
                self.pin_bottom = false
                self.prepend_height = null
                local adj = self.scroll.get_vadjustment()
                if (adj.get_page_size() > 0 && adj.get_upper() <= adj.get_page_size()) self._show_older()
            }
        }
        if (clock != null && scroll.get_mapped()) {
            handler = clock.connect("after-paint", finish)
            scroll.queue_draw()
        }
        // Hidden windows may stop receiving frames.
        fallback = sqgi.timeout_add(handler ? 500 : 1, function() {
            fallback = 0
            finish()
            return false
        })
    }

    function _show_older() {
        if (feed_busy || feed_first <= 0) return
        pin_bottom = false
        follow_latest = false
        prepend_height = scroll.get_vadjustment().get_upper()
        // The former first message may now belong to a group above it.
        // Replace its standalone header and date divider at the page boundary.
        local id = feed_messages[feed_first].id
        if (id in feed_bodies) delete feed_bodies[id]
        if (MD.get_date_key(feed_messages[feed_first].get("timestamp", null)) != "")
            msg_box.remove(msg_box.get_first_child())
        msg_box.remove(msg_box.get_first_child())
        feed_first++
        _render_page(PAGE_SIZE + 1)
    }

    // Prepend newest first so the composer and the latest conversation are
    // usable immediately. Don't create offscreen history until someone scrolls.
    function _render_page(count = PAGE_SIZE) {
        local order = []
        local end = feed_first
        feed_first = end > count ? end - count : 0
        for (local i = end - 1; i >= feed_first; i--) order.append(i)
        feed_busy = true
        local generation = ++feed_generation
        local self = this
        local msgs = feed_messages
        local first = feed_first
        W.render_batches(order, @() self.feed_generation == generation,
            function(index) { self._render_row(msgs, index, true, first) },
            function(more) {
                if (more) return
                self.feed_busy = false
                self._finish_scroll()
            })
    }

    function refresh_messages(scroll_to_bottom = false, reuse = false) {
        local cid = state.selected_channel_id
        local msgs = cid != null && cid in state.messages ? state.messages[cid] : []
        load_older_btn.set_visible(msgs.len() >= 15 && state.mode == "connected")
        local switched = cid != feed_channel
        if (switched) _switch_feed(cid)
        if (switched || scroll_to_bottom) {
            follow_latest = true
            prepend_height = null
        }
        local start = switched || reuse ? _reuse_index(msgs) : null
        if (start != null) {
            feed_first += start - feed_messages.len()
            feed_messages = clone msgs
            for (local i = start; i < msgs.len(); i++) _render_row(msgs, i, false, feed_first)
            if (switched || (scroll_to_bottom && start < msgs.len())) {
                pin_bottom = true
                _scroll_to_end()
                _finish_scroll()
            }
            return
        }

        local count = PAGE_SIZE
        if (!scroll_to_bottom && !switched && feed_messages != null && feed_messages.len() - feed_first > count)
            count = feed_messages.len() - feed_first
        feed_generation++
        feed_messages = clone msgs
        feed_busy = false
        feed_first = msgs.len()
        pin_bottom = scroll_to_bottom
        prepend_height = null
        selection.clear()
        feed_bodies = {}
        W.clear_box(msg_box)
        if (msgs.len() == 0) {
            local text = cid == null ? "Select a channel or Direct Message to start chatting." : "No messages yet. Say hello!"
            local empty = W.make_label(text, "chat-header-topic")
            empty.set_halign(Gtk.Align.center)
            empty.set_margin_top(36)
            msg_box.append(empty)
            pin_bottom = false
            return
        }
        _render_page(count)
    }
}

return {ChatView = ChatView, PAGE_SIZE = PAGE_SIZE}
