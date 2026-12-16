#!/usr/bin/env sqgi
// src/main.nut — VDC: Native GTK 4 + Libadwaita Discord Client for SQGI

local Gtk = import("Gtk", "4.0")
local Adw = import("Adw", "1")
local Gdk = import("Gdk", "4.0")
local Gio = import("Gio")
local GLib = import("GLib")
local Icon = import("app_icon.nut")
local Gst = import("Gst")

GLib.set_prgname(Icon.APP_ID)
GLib.set_application_name("VDC")
// A development launch should never dispatch to or replace an installed AppImage.
local dev = GLib.getenv("VDC_DEV") == "1" || GLib.getenv("PISSCHORD_DEV") == "1"
if (!dev) Icon.install_appimage_entry()
Gst.init(null)

local Config         = import("config.nut")
local StorageMod     = import("storage.nut")
local StateMod       = import("state.nut")
local RestMod        = import("rest.nut")
local GuildAdmin     = import("guild_admin.nut")
local Servers        = import("server_actions.nut")
local Settings       = import("server_settings.nut")
local W              = import("ui/widgets.nut")
local Roster         = import("roster.nut")
local Gifs           = import("gifs.nut")
local Translation    = import("translation.nut")
local Members        = import("member_actions.nut")
local GatewayMod     = import("gateway.nut")
local MediaMod       = import("media.nut")
local Theme          = import("theme.nut")
local VoiceMod       = import("voice.nut")

local LoginViewMod   = import("ui/login_view.nut")
local GuildRailMod   = import("ui/guild_rail.nut")
local ChannelBarMod  = import("ui/channel_sidebar.nut")
local TrayMod        = import("tray.nut")
local PTT            = import("ui/ptt.nut")
local AudioPanel     = import("ui/audio_panel.nut")
local VoiceBarMod    = import("ui/voice_bar.nut")
local ChatViewMod    = import("ui/chat_view.nut")
local MemberListMod  = import("ui/member_list.nut")
local Dialogs        = import("ui/dialogs.nut")
local Layout         = import("ui/layout.nut")

local app = Adw.Application.new(Icon.APP_ID, dev ? Gio.ApplicationFlags.non_unique : 0)

local main_window = null
app.connect("activate", function() {
    if (main_window != null) { main_window.present(); return }
    local storage = StorageMod.LocalStorage()
    local cfg = storage.load_settings(Config.load_config())
    local state = StateMod.AppState(cfg, storage)
    local rest = RestMod.DiscordRest()
    local gateway = GatewayMod.DiscordGateway(state)
    local media = MediaMod.MediaCache()
    local voice = VoiceMod.VoiceManager(state, gateway)

    local persist_timer = 0
    local flush_config = function() {
        if (persist_timer != 0) {
            try { sqgi.source_remove(persist_timer) } catch (e) {}
            persist_timer = 0
        }
        storage.save_settings(state.config)
        Config.save_config(state.config)
    }
    local persist_config = function(immediate = false) {
        if (immediate) {
            flush_config()
            return
        }
        if (persist_timer != 0) return
        persist_timer = sqgi.timeout_add(800, function() {
            persist_timer = 0
            storage.save_settings(state.config)
            Config.save_config(state.config)
            return false
        })
    }

    Theme.apply_theme(cfg.theme)

    local win = Gtk.ApplicationWindow.new(app)
    main_window = win
    Icon.register_icon(win)
    win.set_title(dev ? "VDC (source)" : "VDC")
    win.set_default_size(cfg.window_width, cfg.window_height)

    // Top-level stack: "login" screen vs "app" (4-pane Discord client)
    local root_stack = Gtk.Stack.new()
    root_stack.set_transition_type(Gtk.StackTransitionType.crossfade)

    local app_vbox = Gtk.Box.new(Gtk.Orientation.vertical, 0)
    app_vbox.add_css_class("main-root")

    local status_banner = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    status_banner.add_css_class("status-banner")
    status_banner.set_visible(false)
    local banner_lbl = Gtk.Label.new("")
    banner_lbl.set_hexpand(true)
    banner_lbl.set_xalign(0.0)
    status_banner.append(banner_lbl)

    local banner_close_btn = Gtk.Button.new_with_label("✕")
    banner_close_btn.add_css_class("msg-action-btn")
    banner_close_btn.connect("clicked", function() { status_banner.set_visible(false) })
    status_banner.append(banner_close_btn)
    app_vbox.append(status_banner)

    local show_banner = function(text, style_class = "") {
        banner_lbl.set_label(text)
        status_banner.remove_css_class("error")
        if (style_class != "") status_banner.add_css_class(style_class)
        status_banner.set_visible(true)
    }

    local chat_view = null
    local layout = null
    local login_view = null
    local actions = {}

    actions.notify_info <- function(msg) {
        show_banner(msg, "")
    }

    actions.join_voice_channel <- function(gid, cid, cname) {
        if (gid == null || cid == null) return
        voice.join_channel(gid, cid, cname)
    }

    actions.watch_video <- function(gid, cid, uid, screen) {
        if (!voice.is_connected() || voice.guild_id != gid || voice.channel_id != cid) {
            show_banner("Join this voice channel first to watch video.")
            return
        }
        voice.watch(uid, screen)
    }

    actions.open_login <- function(message = "") {
        login_view.reset_form(message)
        root_stack.set_visible_child_name("login")
    }

    state.bus.on("audio_settings_changed", function(_) { persist_config() })
    actions.open_audio <- function(parent) { AudioPanel.open(parent, voice) }

    actions.set_close_to_tray <- function(enabled) {
        state.config.close_to_tray <- enabled
        persist_config()
    }

    actions.open_settings <- function() {
        Dialogs.open_settings_dialog(win, state, actions)
    }

    actions.open_quick_switcher <- function() {
        if (root_stack.get_visible_child_name() == "app") {
            Dialogs.open_quick_switcher(win, state, actions)
        }
    }

    // Covers the rail, startup restoration, and Quick Switcher navigation.
    local pending_permissions = {}
    state.bus.on("guild_selected", function(gid) {
        if (state.mode != "connected" || gid == null || !(gid in state.guilds)) return
        if (state.my_role_ids(gid) != null && !state.missing_roles(gid)) return
        local guild = state.guilds[gid]
        if (gid in pending_permissions && pending_permissions[gid] == guild) return
        pending_permissions[gid] <- guild
        local load = async function() {
            try {
                await GuildAdmin.load_permissions(state, rest, gid)
            } catch (e) {
                if (state.selected_guild_id == gid && gid in state.guilds && state.guilds[gid] == guild) {
                    show_banner("Could not load server permissions. Reselect the server to retry. " + e, "error")
                }
            }
            if (gid in pending_permissions && pending_permissions[gid] == guild) delete pending_permissions[gid]
        }
        load()
    })

    actions.owns_guild <- function(gid) { return state.owns_guild(gid) }
    actions.open_edit_guild <- function(gid) {
        if (state.can_manage_guild(gid)) {
            Dialogs.open_edit_guild_dialog(win, state.guilds[gid], actions, media)
        }
    }

    actions.edit_guild <- function(gid, patch, done) {
        local task = async function() {
            await GuildAdmin.save(state, rest, gid, patch)
            done(null)
            show_banner("Server updated.", "")
        }
        task().catch(function(e) { done(e.tostring()) })
    }

    actions.open_create_channel <- function(gid, parent_id = null, category = false) {
        if (state.can_place_channel(gid, parent_id)) {
            Dialogs.open_create_channel_dialog(win, gid, state, actions, parent_id, category)
        }
    }

    actions.open_edit_channel <- function(cid, destination = null) {
        if (state.can_edit_channel(cid)) {
            Dialogs.open_edit_channel_dialog(win, state.channels[cid], state, actions, destination)
        }
    }

    actions.save_channel <- function(gid, cid, fields, sync, done) {
        local task = async function() {
            local saved = null
            try {
                saved = await GuildAdmin.save_channel(state, rest, gid, cid, fields, sync)
            } catch (e) {
                done(e.tostring())
                return
            }
            done(null)
            local ctype = ("type" in saved) ? saved.type : 0
            if (cid == null && state.selected_guild_id == gid && (ctype == 0 || ctype == 5)) {
                actions.open_channel(saved.id.tostring())
            }
            local kind = ctype == 4 ? "category" : "channel"
            show_banner((cid == null ? "Created " : "Updated ") + kind + " “" + saved.name + "”.")
        }
        task().catch(function(e) { show_banner("Could not display the saved channel. " + e, "error") })
    }

    actions.delete_channel <- function(cid) {
        if (!state.can_edit_channel(cid)) {
            show_banner("You no longer have permission to manage this channel.", "error")
            return
        }
        local task = async function() {
            await rest.delete_channel(cid)
            state.remove_channel(cid)
            state.bus.emit("channels_updated", null)
            if (state.selected_channel_id == cid) {
                actions.select_guild_and_default_channel(state.selected_guild_id)
            }
            show_banner("Channel deleted.", "")
        }
        task().catch(function(e) {
            show_banner("Failed to delete channel: " + e, "error")
        })
    }

    actions.connect_live <- function(token, auth_type) {
        if (voice.channel_id != null) voice.leave_channel()
        state.config.token <- token
        state.config.auth_type <- auth_type
        persist_config(true)

        state.reset_data()
        state.read_states = storage.load_read_states()
        rest.set_auth(token, auth_type)
        root_stack.set_visible_child_name("app")
        login_view.reset_form()
        show_banner("Connecting to Discord Gateway v10...", "")
        gateway.connect(token, auth_type)
    }

    actions.logout <- function() {
        voice.leave_channel()
        gateway.disconnect()
        state.reset_data()
        state.me = null
        state.config.token <- ""
        persist_config(true)
        status_banner.set_visible(false)
        actions.open_login("Signed out.")
    }

    actions.clear_local_cache <- function() {
        storage.clear_cache()
        show_banner("Cleared local SQLite cache.", "")
    }

    actions.set_theme <- function(theme_name) {
        state.config.theme <- theme_name
        persist_config()
        Theme.apply_theme(theme_name)
        state.bus.emit("theme_changed", theme_name)
    }

    actions.set_chat_background <- function(background) {
        state.config.chat_background <- background
        chat_view.background.update(background)
        persist_config()
    }

    actions.set_compact_mode <- function(enabled) {
        state.config.compact_mode <- enabled
        persist_config()
        state.bus.emit("theme_changed", state.config.theme)
    }

    actions.set_layout <- function(mode) {
        if (mode != "official" && mode != "vdc") return
        state.config.layout <- mode
        layout.apply(mode)
        persist_config()
    }

    actions.set_notifications <- function(enabled) {
        state.config.notifications <- enabled
        persist_config()
    }

    actions.toggle_members <- function() {
        if (layout.modern) {
            layout.show_page(layout.page == "people" ? "channels" : "people")
            return
        }
        state.show_members = !state.show_members
        state.config.show_members <- state.show_members
        persist_config()
        state.bus.emit("members_toggled", state.show_members)
    }

    actions.set_status <- function(status, custom_text) {
        gateway.send_presence(status, custom_text)
        state.bus.emit("presence_updated", state.me != null ? state.me.id : null)
    }

    local navigation = 0
    state.bus.on("connection_changed", function(_) { state.history_checked.clear() })
    actions.open_channel <- function(channel_id, fallback_cids = null) {
        if (channel_id == null) return
        local cid = channel_id.tostring()
        local generation = ++navigation
        local current = @() generation == navigation && state.selected_channel_id == cid && state.mode == "connected"
        state.hydrate_channel_from_storage(cid, ChatViewMod.PAGE_SIZE)
        state.select_channel(cid)
        state.config.last_channel_id <- cid
        state.config.last_guild_id <- state.selected_guild_id
        if (!("last_channel_by_guild" in state.config) || typeof(state.config.last_channel_by_guild) != "table") {
            state.config.last_channel_by_guild <- {}
        }
        local gkey = (state.selected_guild_id != null) ? state.selected_guild_id.tostring() : "__dm"
        state.config.last_channel_by_guild[gkey] <- cid
        persist_config()

        if (state.mode == "connected") {
            local fetch_task = async function() {
                if (!state.history_is_current(cid)) {
                    local msgs = await rest.get_messages(cid, 50, null)
                    if (!current() || typeof(msgs) != "array") return
                    state.set_channel_messages(cid, msgs, false)
                    state.mark_channel_read(cid)
                    state.bus.emit("messages_reloaded", cid)
                }
                if (current() && state.messages[cid].len() > 0) {
                    try { await rest.ack_message(cid, state.messages[cid].top().id.tostring()) } catch (e) {}
                }
            }
            fetch_task().catch(function(e) {
                if (!current()) return
                local err_s = e.tostring()
                // If auto-picking a guild's default channel hits 403, try the next viewable channel silently
                if (fallback_cids != null && fallback_cids.len() > 0 && err_s.find("403") != null) {
                    local next_cid = fallback_cids[0]
                    local rest_cids = fallback_cids.slice(1)
                    actions.open_channel(next_cid, rest_cids)
                    return
                }
                show_banner("Failed to load messages: " + err_s, "error")
            })
        }
    }

    actions.select_guild_and_default_channel <- function(guild_id) {
        local generation = ++navigation
        state.select_guild(guild_id)
        if (guild_id == null) {
            // Restore last viewed DM if available
            local last_dm = null
            if ("last_channel_by_guild" in state.config && typeof(state.config.last_channel_by_guild) == "table" && "__dm" in state.config.last_channel_by_guild) {
                last_dm = state.config.last_channel_by_guild["__dm"]
            }
            if (last_dm != null && last_dm in state.channels) {
                actions.open_channel(last_dm)
            } else {
                local dms = state.get_sorted_dm_channels()
                if (dms.len() > 0) actions.open_channel(dms[0])
                else state.select_channel(null)
            }
            return
        }

        local pick_first = function() {
            local viewable = state.get_viewable_text_channels(guild_id)
            if (viewable.len() == 0) return false

            // Prefer the last channel viewed in this server if still viewable
            local saved_cid = null
            if ("last_channel_by_guild" in state.config && typeof(state.config.last_channel_by_guild) == "table" && guild_id in state.config.last_channel_by_guild) {
                saved_cid = state.config.last_channel_by_guild[guild_id]
            }
            if (saved_cid != null) {
                local rest_cids = []
                local found = false
                foreach (cid in viewable) {
                    if (cid == saved_cid) found = true
                    else rest_cids.append(cid)
                }
                if (found) {
                    actions.open_channel(saved_cid, rest_cids)
                    return true
                }
            }

            actions.open_channel(viewable[0], viewable.slice(1))
            return true
        }

        if (pick_first()) return

        state.select_channel(null)
        // Fallback: fetch channels via REST if READY omitted them
        if (state.mode == "connected") {
            local task = async function() {
                local chs = await rest.get_guild_channels(guild_id)
                if (generation != navigation || state.selected_guild_id != guild_id) return
                if (typeof(chs) == "array") {
                    foreach (ch in chs) {
                        ch["guild_id"] <- guild_id
                        state.upsert_channel(ch)
                    }
                    state.bus.emit("channels_updated", null)
                    if (!pick_first()) state.select_channel(null)
                }
            }
            task().catch(function(e) {
                if (generation == navigation) show_banner("Failed to load channels: " + e, "error")
            })
        }
    }

    actions.jump_to <- function(guild_id, channel_id) {
        state.select_guild(guild_id)
        actions.open_channel(channel_id)
    }

    actions.mark_guild_read <- function(gid) {
        local reads = Servers.mark_read(state, gid)
        if (reads.len() && state.mode == "connected" && rest.auth_type != "bot") {
            rest.request("POST", "/read-states/ack-bulk", {read_states=reads})
                .catch(function(e) { show_banner("Read status changed locally. Discord sync failed. " + e, "error") })
        }
    }
    actions.mark_current_guild_read <- function() { actions.mark_guild_read(state.selected_guild_id) }

    state.bus.on("guild_removed", function(gid) {
        if (voice.guild_id == gid) voice.leave_channel()
        if (state.selected_guild_id == gid) actions.select_guild_and_default_channel(null)
    })

    actions.server_action <- function(gid, op, value = null, done = null) {
        Servers.run(state, rest, gid, op, value).then(function(result) {
            if (op == "invite") {
                W.copy_to_clipboard(result)
                show_banner("Invite link copied.")
            }
            if (done != null) done(null, result)
        }).catch(function(e) {
            if (done != null) done(e.tostring(), null)
            else show_banner("Could not update the server. " + e, "error")
        })
    }

    actions.load_older_messages <- function() {
        local cid = state.selected_channel_id
        if (cid == null || state.mode != "connected") return
        if (!(cid in state.messages) || state.messages[cid].len() == 0) return
        local oldest_id = state.messages[cid][0].id.tostring()

        local task = async function() {
            local older = await rest.get_messages(cid, 50, oldest_id)
            if (typeof(older) == "array" && older.len() > 0) {
                state.set_channel_messages(cid, older, true)
                state.bus.emit("messages_prepended", cid)
            } else {
                show_banner("Reached the beginning of channel history.", "")
            }
        }
        task().catch(function(e) {
            show_banner("Failed to load older messages: " + e, "error")
        })
    }

    actions.search_remote <- function(guild_id, query, callback) {
        if (state.mode != "connected" || guild_id == null || state.config.auth_type == "bot") return
        local task = async function() {
            local res = await rest.search_guild(guild_id, query)
            local found = []
            if (typeof(res) == "table" && "messages" in res && typeof(res.messages) == "array") {
                foreach (group in res.messages) {
                    if (typeof(group) == "array") {
                        foreach (m in group) {
                            if (m != null && "hit" in m && m.hit == true) {
                                found.append(m)
                            }
                        }
                    }
                }
            }
            callback(found)
        }
        task().catch(function(e) {})
    }

    actions.start_reply <- function(msg) {
        state.editing_message = null
        state.replying_to = msg
        state.bus.emit("composer_state_changed", null)
        if (chat_view != null) chat_view.text_view.grab_focus()
    }

    actions.start_edit <- function(msg) {
        state.replying_to = null
        state.editing_message = msg
        state.bus.emit("composer_state_changed", null)
        if (chat_view != null) {
            chat_view.set_composer_text(("content" in msg && msg.content != null) ? msg.content : "")
        }
    }

    actions.edit_last_own_message <- function() {
        local cid = state.selected_channel_id
        if (cid == null || state.me == null || !(cid in state.messages)) return
        local arr = state.messages[cid]
        for (local i = arr.len() - 1; i >= 0; i--) {
            local m = arr[i]
            if ("author" in m && m.author != null && m.author.id.tostring() == state.me.id.tostring()) {
                actions.start_edit(m)
                return
            }
        }
    }

    actions.cancel_reply_or_edit <- function() {
        local was_editing = (state.editing_message != null)
        state.replying_to = null
        state.editing_message = null
        state.bus.emit("composer_state_changed", null)
        if (was_editing && chat_view != null) {
            chat_view.set_composer_text("")
        }
    }

    actions.translate <- Translation.translate
    actions.save_translation_languages <- function() { persist_config() }
    actions.save_gif_favorites <- function() { persist_config() }
    actions.related_gifs <- function(query, done) {
        if (state.mode != "connected") { done([]); return }
        Gifs.related(rest,query).then(done).catch(function(e) { done([]) })
    }
    actions.search_gifs <- function(query, done) {
        if (state.mode != "connected") { done([], "Connect to Discord to search GIFs."); return }
        Gifs.search(rest,query).then(function(items) { done(items,null) }).catch(function(e) {
            done([], "Discord GIF search is unavailable. Try again or open Favorites.")
        })
    }

    actions.submit_message <- function(content) {
        local cid = state.selected_channel_id
        if (cid == null || state.mode != "connected") return

        if (state.editing_message != null) {
            local target = state.editing_message
            state.editing_message = null
            state.bus.emit("composer_state_changed", null)

            local task = async function() {
                local updated = await rest.edit_message(cid, target.id.tostring(), content)
                if (updated != null) {
                    state.update_message(updated)
                    state.bus.emit("message_updated", updated)
                }
            }
            task().catch(function(e) {
                show_banner("Failed to edit message: " + e, "error")
            })
            return
        }

        local reply_id = (state.replying_to != null) ? state.replying_to.id.tostring() : null
        local files = clone state.pending_files
        state.replying_to = null
        state.pending_files = []
        state.bus.emit("composer_state_changed", null)

        local send_task = async function() {
            local sent = null
            if (files.len() > 0) {
                sent = await rest.send_message_with_files(cid, content, files, reply_id)
            } else {
                sent = await rest.send_message(cid, content, reply_id)
            }
            if (sent != null) {
                if (state.append_message(sent)) {
                    state.bus.emit("message_created", sent)
                }
            }
        }
        send_task().catch(function(e) {
            show_banner("Failed to send message: " + e, "error")
        })
    }

    actions.delete_message <- function(msg) {
        local cid = msg.channel_id.tostring()
        local mid = msg.id.tostring()
        local task = async function() {
            await rest.delete_message(cid, mid)
            state.delete_message(cid, mid)
            state.bus.emit("message_deleted", { channel_id = cid, id = mid })
        }
        task().catch(function(e) {
            show_banner("Failed to delete message: " + e, "error")
        })
    }

    actions.fetch_reaction_users <- function(msg, emoji_api, reaction, limit, done) {
        if (state.mode != "connected") { done(null); return }
        rest.get_reaction_users(msg.channel_id, msg.id, emoji_api, reaction, limit)
            .then(done).catch(function(e) { done(null) })
    }

    actions.toggle_reaction <- function(msg, emoji_api, ename, eid, currently_reacted) {
        local cid = msg.channel_id.tostring()
        local mid = msg.id.tostring()
        local task = async function() {
            if (currently_reacted) await rest.remove_reaction(cid, mid, emoji_api)
            else await rest.add_reaction(cid, mid, emoji_api)
        }
        task().catch(function(e) {
            show_banner("Reaction failed: " + e, "error")
        })
    }

    actions.toggle_pin <- function(msg) {
        local cid = msg.channel_id.tostring()
        local mid = msg.id.tostring()
        local is_pinned = ("pinned" in msg && msg.pinned == true)
        local task = async function() {
            if (is_pinned) await rest.unpin_message(cid, mid)
            else await rest.pin_message(cid, mid)
            msg["pinned"] <- !is_pinned
            state.bus.emit("message_updated", msg)
        }
        task().catch(function(e) {
            show_banner("Pin toggle failed: " + e, "error")
        })
    }

    actions.fetch_pins <- function(cid, callback) {
        local task = async function() {
            local list = await rest.get_pins(cid)
            state.pins[cid] <- (typeof(list) == "array") ? list : []
            callback(state.pins[cid])
        }
        task().catch(function(e) {
            callback([])
        })
    }

    actions.send_typing <- function() {
        if (state.mode != "connected" || state.selected_channel_id == null) return
        local cid = state.selected_channel_id
        local task = async function() {
            await rest.trigger_typing(cid)
        }
        task().catch(function(e) {})
    }

    actions.member_action <- function(gid, uid, op, value = null, done = null) {
        local task = async function() {
            if (state.mode != "connected" || state.me == null) throw "Connect to Discord first."
            if (op == "message" || op == "call") {
                local cid = await Members.direct_channel(state, rest, uid)
                actions.jump_to(null, cid)
                if (op == "call" && voice.channel_id != cid) {
                    voice.join_channel(null, cid, state.get_display_name(uid), function(ready_cid) {
                        rest.request("POST", "/channels/" + ready_cid + "/call/ring", {recipients=[uid]})
                            .catch(function(e) {
                                if (voice.channel_id == ready_cid) show_banner("Could not ring this user. " + e, "error")
                            })
                    })
                }
            } else if (op == "invite") {
                await Members.invite(state, rest, value, uid)
                show_banner("Server invite sent.")
            } else if (["friend", "block", "unblock", "ignore", "unignore"].find(op) != null) {
                await Members.relationship(state, rest, uid, op)
                if (op == "friend") show_banner(state.relationships[uid].type == 1 ? "Friend added." : "Friend request sent.")
            } else {
                await Members.manage(state, rest, gid, uid, op, value)
            }
            if (done != null) done(null)
        }
        task().catch(function(e) {
            if (done != null) done(e.tostring())
            else show_banner("Could not complete this action. " + e, "error")
        })
    }
    actions.open_dm_with_user <- function(user_id) {
        actions.member_action(null, user_id.tostring(), "message")
    }

    // Coalesce rapid channel changes before replacing the active member ranges.
    local roster_timer = 0
    local request_roster = function(_) {
        if (roster_timer != 0) sqgi.source_remove(roster_timer)
        roster_timer = sqgi.timeout_add(130, function() {
            roster_timer = 0
            Roster.subscribe(gateway)
            return false
        })
    }
    state.bus.on("channel_selected", request_roster)
    state.bus.on("guild_selected", request_roster)
    state.bus.on("members_toggled", request_roster)
    actions.more_members <- function() { Roster.subscribe(gateway, true) }
    actions.lookup_author <- Roster.author_lookup(gateway)

    // Build Login screen + 4-pane App view
    login_view         = LoginViewMod.LoginView(state, rest, actions)
    local guild_rail   = GuildRailMod.GuildRail(state, media, actions)
    local channel_bar  = ChannelBarMod.ChannelSidebar(state, media, actions)
    local voice_bar    = VoiceBarMod.VoiceBar(state, voice)
    channel_bar.voice_slot.append(voice_bar.root)
    chat_view          = ChatViewMod.ChatView(state, media, actions, win)
    local member_list  = MemberListMod.MemberList(state, media, actions)

    layout = Layout.Layout(state, actions, guild_rail, channel_bar, chat_view, member_list)
    app_vbox.append(layout.root)

    root_stack.add_named(login_view.root, "login")
    root_stack.add_named(app_vbox, "app")

    // Gateway status & desktop notifications
    state.bus.on("connection_changed", function(mode) {
        if (mode == "connected") {
            status_banner.set_visible(false)
        } else if (mode == "connecting") {
            show_banner("Connecting to Discord Gateway...", "")
        }
    })

    state.bus.on("gateway_error", function(err) {
        show_banner("Gateway: " + err, "error")
    })

    state.bus.on("auth_failed", function(err) {
        voice.leave_channel()
        actions.open_login(err)
    })

    state.bus.on("ready", function(_) {
        status_banner.set_visible(false)
        if (state.config.last_guild_id != null && state.config.last_guild_id in state.guilds) {
            state.select_guild(state.config.last_guild_id)
            if (state.config.last_channel_id != null && state.config.last_channel_id in state.channels) {
                actions.open_channel(state.config.last_channel_id)
            } else {
                actions.select_guild_and_default_channel(state.config.last_guild_id)
            }
        } else if (state.guild_order.len() > 0) {
            actions.select_guild_and_default_channel(state.guild_order[0])
        } else if (state.dm_channels.len() > 0) {
            actions.open_channel(state.dm_channels[0])
        }
    })

    // Bot tokens receive guilds asynchronously via GUILD_CREATE after READY
    state.bus.on("guilds_updated", function(gid) {
        if (state.config.auth_type == "bot" && state.selected_guild_id == null && state.selected_channel_id == null && state.guild_order.len() > 0) {
            actions.select_guild_and_default_channel(state.guild_order[0])
        }
    })

    state.bus.on("message_created", function(msg) {
        if (!state.config.notifications || state.me == null || msg == null) return
        if (msg.get("author", null) != null && state.hidden_author(msg.author.id.tostring())) return
        if ("author" in msg && msg.author != null && msg.author.id.tostring() == state.me.id.tostring()) return
        local cid = msg.channel_id.tostring()
        if (cid == state.selected_channel_id && win.is_active()) return

        local is_dm = (cid in state.channels && "type" in state.channels[cid] && (state.channels[cid].type == 1 || state.channels[cid].type == 3))
        local mentioned = ("mention_everyone" in msg && msg.mention_everyone == true)
        if (!mentioned && "mentions" in msg && typeof(msg.mentions) == "array") {
            foreach (u in msg.mentions) {
                if (u != null && "id" in u && u.id.tostring() == state.me.id.tostring()) {
                    mentioned = true
                    break
                }
            }
        }
        local gid = state.channels.get(cid, {}).get("guild_id", msg.get("guild_id", null))
        if (is_dm || Settings.should_notify(state, gid, cid, mentioned)) {
            try {
                local aname = ("author" in msg && msg.author != null) ? state.get_display_name(msg.author.id, gid) : "Discord"
                local notif = Gio.Notification.new(aname)
                notif.set_body(("content" in msg && msg.content != null) ? msg.content : "Sent an attachment")
                app.send_notification("vdc-msg-" + msg.id.tostring(), notif)
            } catch (e) {}
        }
    })

    // Global keyboard shortcuts (SQGI signal handlers omit the emitter arg)
    PTT.bind_window(win, voice)
    local win_keys = Gtk.EventControllerKey.new()
    win_keys.connect("key-pressed", function(keyval, keycode, mods) {
        local ctrl_down = (mods & Gdk.ModifierType.control_mask) != 0
        if (root_stack.get_visible_child_name() == "app") {
            if (ctrl_down && (mods & Gdk.ModifierType.shift_mask) != 0 && (keyval == Gdk.KEY_l || keyval == Gdk.KEY_L)) {
                actions.set_layout(layout.modern ? "official" : "vdc")
                return true
            }
            if (layout.modern && ctrl_down && (keyval == Gdk.KEY_i || keyval == Gdk.KEY_I)) {
                layout.show_page(layout.page == "inbox" ? "channels" : "inbox")
                return true
            }
            if (layout.modern && (mods & Gdk.ModifierType.alt_mask) != 0 && (keyval == Gdk.KEY_Left || keyval == Gdk.KEY_Right)) {
                layout.move(keyval == Gdk.KEY_Left ? -1 : 1)
                return true
            }
        }
        if (ctrl_down && (keyval == Gdk.KEY_k || keyval == Gdk.KEY_K)) {
            actions.open_quick_switcher()
            return true
        }
        if (ctrl_down && (keyval == Gdk.KEY_f || keyval == Gdk.KEY_F)) {
            if (root_stack.get_visible_child_name() == "app") chat_view.toggle_search()
            return true
        }
        if (ctrl_down && keyval == Gdk.KEY_comma) {
            actions.open_settings()
            return true
        }
        return false
    })
    win.add_controller(win_keys)

    local tray = TrayMod.Tray(win)
    win.connect("close-request", function() {
        if (tray.close_to_tray(state.config.close_to_tray)) return true
        main_window = null
        flush_config()
        voice.leave_channel()
        gateway.disconnect()
        storage.close()
        return false
    })

    win.set_child(root_stack)
    win.present()

    // Auto-connect if a saved token exists, otherwise show the Sign In screen
    if ("token" in cfg && cfg.token != null && cfg.token.len() > 10) {
        actions.connect_live(cfg.token, cfg.auth_type)
    } else {
        actions.open_login()
    }
})

app.run(0, null)
