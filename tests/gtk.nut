// Offline GTK smoke test. No account, storage, or network requests.
local GLib = import("GLib")
if (GLib.getenv("WAYLAND_DISPLAY") != "wayland-test" || GLib.getenv("GDK_BACKEND") != "wayland" || GLib.getenv("DISPLAY") != null) throw "Run sqgi tests/headless.nut"
local Gtk = import("Gtk", "4.0")
local Adw = import("Adw", "1")
local Gio = import("Gio")
local Gdk = import("Gdk", "4.0")
local Pango = import("Pango")
local Viewer = import("../src/ui/image_viewer.nut")
local Icon = import("../src/app_icon.nut")
local Voice = import("../src/voice.nut")
local PTT = import("../src/ui/ptt.nut")
local AudioPanel = import("../src/ui/audio_panel.nut")
local VoiceBar = import("../src/ui/voice_bar.nut")
local State = import("../src/state.nut")
local Config = import("../src/config.nut")
local Media = import("../src/media.nut")
local Theme = import("../src/theme.nut")
local Rail = import("../src/ui/guild_rail.nut")
local Sidebar = import("../src/ui/channel_sidebar.nut")
local Chat = import("../src/ui/chat_view.nut")
local Roster = import("../src/roster.nut")
local Members = import("../src/ui/member_list.nut")
local ServerMenu = import("../src/ui/server_menu.nut")
local Menu = import("../src/ui/member_menu.nut")
local GifView = import("../src/ui/gif_view.nut")
local Inline = import("../src/ui/inline_emoji.nut")
local Dialogs = import("../src/ui/dialogs.nut")
local W = import("../src/ui/widgets.nut")

Adw.init()
GLib.log_set_always_fatal(GLib.LogLevelFlags.level_critical | GLib.LogLevelFlags.level_warning)
local state = State.AppState(Config.default_config())
Theme.apply_theme(state.config.theme)
local media = Media.MediaCache()
assert(media.monogram("🐱 World") == "🐱W")
assert(media.monogram("東京") == "東京")
assert(W.preview_text("☀🌊🪴", 2) == "☀🌊…")
state.me = {id = "10", username = "😸 Cat"}
local guild = {
    id = "100", name = "🐱 World", owner_id = "20",
    verification_level = 1, default_message_notifications = 0, description = "Before",
    roles = [{id = "100", permissions = "1024"}, {id = "200", name = "Admin", permissions = "8"}],
    members = [{user = state.me, roles = ["200"]}],
    channels = [
        {id = "300", name = "general", type = 0},
        {id = "310", name = "Lounge", type = 4, position = 2, permission_overwrites = []},
        {id = "320", name = "Welcome", type = 4, position = 1, permission_overwrites = []}
    ]
}
state.upsert_guild(guild)
local win = Gtk.Window.new()
Icon.register_icon(win)
assert(win.get_icon_name() == Icon.APP_ID)
assert(Gtk.IconTheme.get_for_display(win.get_display()).has_icon(Icon.APP_ID))
win.set_title("VDC UI test")
win.set_default_size(1200, 700)
local submitted = null
local actions = {
    submit_message = function(text) { submitted = text },
    send_typing = function() {},
    fetch_pins = function(cid, cb) { cb([]) },
    search_remote = function(gid, query, cb) { cb([]) }
}
local dialog = null, sent = null, finish = null
local icon_buttons = null, icon_waits = 0
local icon_file = Gio.File.new_for_path(GLib.path_get_dirname(__FILE__)+"/../images/org.vdc.client.png")
actions.owns_guild <- function(gid) { return state.owns_guild(gid) }
actions.open_edit_guild <- function(gid) {
    dialog = Dialogs.open_edit_guild_dialog(win, state.guilds[gid], actions, media,
        function(parent, choose) { choose(icon_file) })
}
actions.edit_guild <- function(gid, patch, done) {
    sent = patch
    finish = done
}
local channel_request = null
actions.open_create_channel <- function(gid, parent_id = null, category = false) {
    dialog = Dialogs.open_create_channel_dialog(win, gid, state, actions, parent_id, category)
}
actions.open_edit_channel <- function(cid, destination = null) {
    dialog = Dialogs.open_edit_channel_dialog(win, state.channels[cid], state, actions, destination)
}
actions.save_channel <- function(gid, cid, fields, sync, done) {
    channel_request = {gid = gid, cid = cid, fields = fields, sync = sync}
    finish = done
}
local rail = Rail.GuildRail(state, media, actions)
local sidebar = Sidebar.ChannelSidebar(state, media, actions)
local voice = Voice.VoiceManager(state, {send_voice_state = function(...) { return true }})
actions.watch_video <- function(gid, cid, uid, screen) { voice.watch(uid, screen) }
local ptt_keys = PTT.bind_window(win, voice)
local dock = VoiceBar.VoiceBar(state, voice)
sidebar.voice_slot.append(dock.root)
local chat = Chat.ChatView(state, media, actions, win)
local members = Members.MemberList(state, media, actions)
local box = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
foreach (view in [rail, sidebar, chat, members]) box.append(view.root)
win.set_child(box)
state.select_guild("100")
state.select_channel("300")
state.append_message({
    id = "400", channel_id = "300", guild_id = "100", author = state.me,
    content = "hello **world** 😸", timestamp = "2025-01-01T00:00:00+00:00"
})
foreach (view in [rail, sidebar, members]) view.refresh()
chat.refresh_all()
win.present()
assert(rail.root.get_first_child().get_policy()[1] == Gtk.PolicyType.external)
local loop = GLib.MainLoop.new(null, false)
local name, save, verification, form
local viewer = null, saved = null, save_waits = 0
local history = [], anchor = null, feed_waits = 0
local member_pop = null, member_request = null
function right_click(btn) {
    local controllers = btn.observe_controllers()
    for (local i=0; i<controllers.get_n_items(); i++) {
        local c = controllers.get_item(i)
        local right = false
        try { right = c.get_button() == 3 } catch(e) {}
        if (right) c.emit("pressed", 1, 5.0, 5.0)
    }
}

local server_request = null, delete_calls = 0, delete_done = null
actions.server_action <- function(gid, op, value=null, done=null) {
    server_request = [gid, op, value]
    if (op=="delete") { delete_calls++; delete_done=done; return }
    if (done == null) return
    if (op=="profile" && value==null) done(null,{can_nick=true,nick="Old",pronouns=null,bio=null})
    else if (op=="move") done(null,[{id=42,name="Folder",guild_ids=["100"]}])
    else done(null,true)
}
function server_entries() {
    assert(rail.menu != null && rail.menu.get_visible())
    local list = rail.menu.get_child().get_child().get_child()
    assert(rail.menu.get_child().measure(Gtk.Orientation.horizontal, -1)[0] >= 180)
    local entries = {}
    for (local b=list.get_first_child(); b!=null; b=b.get_next_sibling()) {
        if (b.has_css_class("server-option"))
            entries[b.get_child().get_first_child().get_first_child().get_label()] <- b
    }
    return entries
}
local gif_url = "https://example.invalid/"+GLib.uuid_string_random()+".gif"
local gif_path = media._cache_path(gif_url)
local gif_data = GLib.base64_decode("R0lGODlhIAAgAPAAAP//AAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQADAAAACH/C0ltYWdlTWFnaWNrDmdhbW1hPTAuNDU0NTQ1ACwAAAAAIAAgAAACHoSPqcvtD6OctNqLs968+w+G4kiW5omm6sq27gubBQAh+QQADAAAACH/C0ltYWdlTWFnaWNrDmdhbW1hPTAuNDU0NTQ1ACwAAAAAIAAgAIAAAP8AAAACHoSPqcvtD6OctNqLs968+w+G4kiW5omm6sq27gubBQA7")
GLib.file_set_contents(gif_path,gif_data,gif_data.len())
local gif_preview=null, gif_query=null, gif_saved=0, gif_late=null
actions.search_gifs <- function(query,done) {
    gif_query=query
    if (query=="old") { gif_late=done; return }
    local items=[]
    for (local i=0;i<24;i++) items.append({url="https://example.invalid/"+query+"/"+i,src=gif_url,preview=null,title="Test GIF"})
    done(items,null)
}
actions.related_gifs <- function(query,done) { done(["more"]) }
actions.save_gif_favorites <- function() {gif_saved++}
function gif_tile(){
    local grid=chat.gif_pop.get_child().get_last_child().get_child().get_child()
    return grid.get_child_at(0,0).get_first_child()
}
local roster_first = null, member_waits = 0
function roster_page(start) {
    local items = []
    for (local i=start; i<start+100 && i<232; i++) {
        if (i==0 || i==71) items.append({group={id=i==0?"online":"offline"}})
        else items.append({member={user={id=(6000+i).tostring(),username="Person"+i},
            roles=[],presence={status=i<71?"online":"offline",activities=[]}}})
    }
    Roster.update(state,{guild_id="800",id="everyone",member_count=230,
        groups=[{id="online",count=70},{id="offline",count=160}],
        ops=[{op="SYNC",range=[start,start+99],items=items}]})
}
local steps = [
    function() {
        local calls=[]
        actions.open_login <- function() { calls.append("login") }
        actions.open_quick_switcher <- function() { calls.append("quick") }
        local buttons=rail.root.get_last_child()
        buttons.get_first_child().emit("clicked")
        buttons.get_last_child().emit("clicked")
        assert(calls.join(",")=="quick,login")
    },
    function() {
        local source = GLib.path_get_dirname(__FILE__) + "/../images/org.vdc.client.png"
        local data = GLib.file_get_contents(source)
        local url = "https://example.invalid/" + GLib.uuid_string_random() + "/test%20picture.png?size=123"
        assert(Viewer.suggested_name(url, null) == "test picture.png")
        assert(Viewer.suggested_name(url, "../photo.jpg") == "photo.jpg")
        local path = media._cache_path(url)
        GLib.file_set_contents(path, data, data.len())
        local target = GLib.getenv("XDG_RUNTIME_DIR") + "/test image.png"
        local write = async function() {
            await media.save_image(url, Gio.File.new_for_path(target))
            saved = GLib.file_get_contents(target) == data
            GLib.unlink(target)
            GLib.unlink(path)
        }
        write().catch(function(e) { saved = false; print("Save error " + e + "\n") })
        viewer = Viewer.open_viewer(win, media, url, Gdk.Texture.new_from_bytes(GLib.Bytes.new(data)))
    },
    function() {
        assert(!viewer.get_decorated() && viewer.get_visible())
        local buttons = viewer.get_child().get_child().get_next_sibling()
        local zoom = buttons.get_first_child()
        zoom.emit("clicked")
        assert(zoom.get_label() == "Fit to screen")
        zoom.emit("clicked")
        buttons.get_last_child().emit("clicked")
        assert(saved)
    },
    function() {
        voice.join_channel("100", "301", "Lounge")
        assert(dock.root.get_visible() && !dock.cam_btn.get_sensitive())
        voice.voice_conn = {ready=true, send=function(opts) {}, close=function() {}}
        voice._event({ready=true})
        voice._event({encrypted=true})
        assert(dock.cam_btn.get_sensitive())
        voice.set_ptt(true, "F8")
        assert(dock.talk_btn.get_visible() && voice.input_closed())
        ptt_keys.emit("key-pressed", Gdk.KEY_F8, 74, 0)
        assert(!voice.input_closed())
        ptt_keys.emit("key-pressed", Gdk.KEY_F8, 74, 0)
        ptt_keys.emit("key-released", Gdk.KEY_F8, 74, 0)
        assert(voice.input_closed())
        voice.set_ptt(false, "F8")
        voice._event({mic={peak=-12,rms=-16,rate=50,source="Virtual Input",sent=450}})
        assert(dock.mic_meter.get_fraction()>0.79 && dock.mic_button.get_label().find("50 packets")!=null)
        state.update_voice_member("100", {channel_id="301", user_id="11", self_video=true, self_stream=true})
        sidebar._append_channel_with_voice("100", {id="301", name="Lounge", type=2, guild_id="100"})
        local live = sidebar.list_box.get_last_child().get_last_child()
        assert(live.get_label() == "LIVE")
        live.get_prev_sibling().emit("clicked")
        assert(dock.viewer != null && dock.waiting.get_visible())
        local frame = GLib.file_get_contents(GLib.path_get_dirname(__FILE__) + "/../images/org.vdc.client.png")
        voice._view_event({view=voice.view_id, frame=GLib.base64_encode(frame)})
        assert(dock.remote_pic.get_paintable() != null && !dock.waiting.get_visible())
    },
    function() {
        dock.viewer.close()
        assert(dock.viewer == null && voice.viewing == null && voice.is_connected())
        sidebar.refresh()
        voice.toggle_webcam("/dev/video9999")
        local png = GLib.file_get_contents(GLib.path_get_dirname(__FILE__) + "/../images/org.vdc.client.png")
        voice._event({preview=GLib.base64_encode(png)})
        assert(dock.preview_pic.get_paintable() != null)
    },
    function() {
        dock.screen_btn.emit("clicked")
        assert(dock.screen_btn.get_label() == "Cancel Sharing" && dock.preview_kind == "webcam")
        voice._stream_event({preview=GLib.base64_encode(GLib.file_get_contents(GLib.path_get_dirname(__FILE__) + "/../images/org.vdc.client.png"))})
        assert(dock.screen_btn.get_label() == "Stop Sharing" && dock.preview_kind == "desktop")
        dock.screen_btn.emit("clicked")
        assert(!voice.screen_on && voice.camera_on && dock.screen_btn.get_label() == "Share Screen")
        dock.cam_btn.emit("clicked")
        assert(!voice.camera_on && dock.preview_pic.get_paintable() == null)
        voice._event({error="Voice UDP discovery timed out"})
        assert(dock.status_lbl.get_label() == "Voice UDP discovery timed out")
        voice.leave_channel()
        assert(!dock.root.get_visible())
    },
    function() {
        chat.set_composer_text(":")
        assert(chat.suggestions.get_visible() && chat.candidates.len() > 1)
        assert(chat._suggestion_key(Gdk.KEY_Down))
        local pick = chat.candidates[1].insert_text
        assert(chat._suggestion_key(Gdk.KEY_Return))
        assert(chat._get_composer_text() == pick + " " && submitted == null)
        chat.text_buf.insert_at_cursor(":WiNk", -1)
        assert(chat._suggestion_key(Gdk.KEY_Tab))
        assert(chat._get_composer_text() == pick + " 😉 ")
        chat.set_composer_text("😄 :joy later")
        chat.text_buf.place_cursor(chat.text_buf.get_iter_at_offset(6))
        chat.suggestions.get_first_child().emit("clicked")
        assert(chat._get_composer_text() == "😄 😂 later")
        assert(chat.text_buf.get_iter_at_mark(chat.text_buf.get_insert()).get_offset() == 3)
        chat.set_composer_text(":rocket")
        assert(chat._suggestion_key(Gdk.KEY_Escape))
        assert(!chat.suggestions.get_visible() && chat._get_composer_text() == ":rocket")
        chat.set_composer_text(":roc")
        assert(!chat._suggestion_key(Gdk.KEY_colon))
        chat.text_buf.insert_at_cursor("ket", -1)
        assert(chat._suggestion_key(Gdk.KEY_colon) && chat._get_composer_text() == "🚀 ")
        // Supply the server preview locally, keeping the fixture offline.
        local png = GLib.file_get_contents(GLib.path_get_dirname(__FILE__) + "/../images/org.vdc.client.png")
        media.textures[media.emoji_url("42")] <- Gdk.Texture.new_from_bytes(GLib.Bytes.new(png))
        guild.emojis <- [{id="42", name="PiWave"}]
        local mixed = Inline.body("Hi 🐱 **:PiWave:** <:Elsewhere:42> https://example.org", state, "100", media)
        local image = mixed.get_first_child().get_first_child()
        assert(image.get_paintable() != null && image.get_pixel_size() == 22)
        local big = Inline.body("<:PiWave:42>", state, null, media)
        assert(big.get_first_child().get_first_child().get_pixel_size() == 44)
        local failed = Inline.icon({emoji_url=@(id) id, load_texture=function(url, cb) { cb(null) }},
            {id="77", name="missing"}, 22)
        assert(failed.get_first_child().get_label() == ":missing:")
        chat.set_composer_text(":piwa")
        assert(chat._suggestion_key(Gdk.KEY_Tab) && chat._get_composer_text() == "<:PiWave:42> ")
        foreach (text in ["12:30", "https://example.org", "word:", "\\:joy", "`code :joy", ":)", ":no_such_emoji"]) {
            chat.set_composer_text(text)
            assert(!chat.suggestions.get_visible())
        }
        chat.set_composer_text("hi @")
        assert(chat.candidates[0].kind == "user" && chat._suggestion_key(Gdk.KEY_Tab))
        assert(chat._get_composer_text() == "hi @😸 Cat ")
        chat.set_composer_text(":D")
        assert(!chat._suggestion_key(Gdk.KEY_Return))
        chat._submit_composer()
        assert(submitted == "😃")
    },
    function() {
        chat.set_composer_text("ok ;) :)! <3 ` ;) ` https://example.org/;) \\;)\n```\n;)\n```")
        chat._submit_composer()
        assert(submitted == "ok 😉 🙂! ❤️ ` ;) ` https://example.org/;) ;)\n```\n;)\n```")
    },
    function() {
        gif_preview=GifView.image(media,gif_url,32,32)
        box.append(gif_preview.root)
        chat.gif_btn.emit("clicked")
    },
    function() {
        assert(gif_query=="" && chat.gif_pop.get_visible())
        local box=chat.gif_pop.get_child()
        local scroll=box.get_last_child()
        local grid=scroll.get_child().get_child()
        assert(gif_tile()!=null && grid.get_child_at(0,11).get_first_child()==null)
        local adj=scroll.get_vadjustment()
        // Weston can leave a transient popover unallocated in kiosk mode.
        if (adj.get_upper()==0) adj.configure(0,0,1242,10,306,306)
        adj.set_value(adj.get_upper())
    },
    function() {
        local box=chat.gif_pop.get_child()
        local grid=box.get_last_child().get_child().get_child()
        assert(gif_query=="more" && gif_tile()==null)
        assert(grid.get_child_at(0,11).get_first_child()!=null && grid.get_child_at(1,23)!=null)
        local search=box.get_first_child()
        search.set_text("old")
        search.emit("activate")
        search.set_text("cats")
        search.emit("activate")
        gif_late([],"stale")
    },
    function() {
        assert(gif_query=="cats")
        local cell=gif_tile()
        assert(gif_preview.texture!=null && !gif_preview.animation.is_static_image())
        assert(gif_preview.root.get_last_child().get_paintable()!=null)
        box.remove(gif_preview.root)
        cell.get_last_child().emit("clicked")
        assert(gif_saved==1)
        chat.gif_pop.get_child().get_first_child().get_next_sibling().get_last_child().emit("clicked")
        gif_tile().get_child().emit("clicked")
        assert(submitted=="https://example.invalid/cats/0")
    },
    function() {
        chat.set_composer_text("Draft")
        chat.gif_btn.emit("clicked")
    },
    function() {
        gif_tile().get_child().emit("clicked")
        assert(chat._get_composer_text().find("https://example.invalid//0")!=null)
        assert(submitted=="https://example.invalid/cats/0")
        chat.set_composer_text("")
        GLib.unlink(gif_path)
    },
    function() {
        assert(sidebar.edit_server_btn.get_visible() && chat.edit_ch_btn.get_visible())
        sidebar._open_header_menu()
    },
    function() { sidebar.header_menu_btn.get_last_child().popdown() },
    function() { sidebar._open_status_popover(sidebar.user_panel.get_first_child()) },
    function() { sidebar.refresh_user_panel() },
    function() { chat._open_pins_popover() },
    function() { chat.pins_btn.get_last_child().popdown() },
    function() { chat.set_composer_text("hello @"); chat._run_search("hello") },
    function() { members._open_profile_popover(members.list_box.get_last_child(), state.me, null, "100") },
    function() { members.refresh(); chat.refresh_all(); rail.refresh(); collectgarbage() },
    function() { chat.emoji_btn.emit("clicked") },
    function() { chat.emoji_btn.get_last_child().popdown() },
    function() { assert(chat.emoji_btn.get_first_child().get_next_sibling() == null) },
    function() {
        local row = sidebar.list_box.get_last_child()
        assert(row.get_last_child().get_tooltip_text() == "Create Channel in Lounge")
        row.get_first_child().emit("clicked")
        assert(sidebar.collapsed_categories["310"])
        sidebar.list_box.get_last_child().get_last_child().emit("clicked")
    },
    function() {
        form = dialog.get_child()
        local types = form.get_first_child().get_next_sibling()
        local picker = types.get_next_sibling().get_next_sibling()
        assert(picker.get_selected() == 2)
        name = picker.get_next_sibling().get_next_sibling()
        name.set_text("Music")
        types.get_last_child().set_active(true)
        assert(!name.get_next_sibling().get_visible())
        save = form.get_last_child().get_last_child()
        save.emit("clicked")
        local fields = channel_request.fields
        assert(fields.type == 2 && fields.parent_id == "310" && !("topic" in fields))
        finish("Test error")
        assert(name.get_text() == "Music" && picker.get_selected() == 2)
        save.emit("clicked")
        finish(null)
        state.bus.emit("channel_placed", "310")
        assert(!sidebar.collapsed_categories["310"])
        actions.open_create_channel("100")
    },
    function() {
        form = dialog.get_child()
        local picker = form.get_first_child().get_next_sibling().get_next_sibling().get_next_sibling()
        assert(picker.get_selected() == 0)
        picker.set_selected(1)
        name = picker.get_next_sibling().get_next_sibling()
        name.set_text("introductions")
        name.get_next_sibling().get_next_sibling().set_text("Say hello!")
        name.emit("activate")
        local fields = channel_request.fields
        assert(fields.type == 0 && fields.parent_id == "320" && fields.topic == "Say hello!")
        finish(null)
        actions.open_create_channel("100", null, true)
    },
    function() {
        form = dialog.get_child()
        name = form.get_first_child().get_next_sibling()
        name.set_text("Games")
        name.emit("activate")
        local fields = channel_request.fields
        assert(fields.type == 4 && fields.len() == 2 && fields.name == "Games")
        finish(null)
        sidebar.dragged_channel = "300"
        assert(sidebar._can_drop("100", "310") && !sidebar._can_drop("100", "300"))
        sidebar.dragged_channel = null
        actions.open_edit_channel("300", "310")
    },
    function() {
        form = dialog.get_child()
        local picker = form.get_first_child().get_next_sibling()
        local sync = picker.get_next_sibling()
        assert(picker.get_selected() == 2 && sync.get_visible() && !sync.get_active())
        sync.set_active(true)
        picker.set_selected(1)
        assert(!sync.get_active())
        form.get_last_child().get_last_child().emit("clicked")
        assert(!channel_request.sync && channel_request.fields.len() == 1 && channel_request.fields.parent_id == "320")
        finish(null)
        state.channels["300"]["parent_id"] <- "320"
        actions.open_edit_channel("300")
    },
    function() {
        form = dialog.get_child()
        local picker = form.get_first_child().get_next_sibling().get_next_sibling().get_next_sibling()
        assert(picker.get_selected() == 1)
        picker.set_selected(0)
        form.get_last_child().get_last_child().emit("clicked")
        assert(channel_request.fields.len() == 1 && channel_request.fields.parent_id == null)
        finish(null)
        sidebar.edit_server_btn.emit("clicked")
    },
    function() {
        form = dialog.get_child()
        name = form.get_first_child().get_next_sibling()
        save = form.get_last_child().get_last_child()
        assert(form.get_last_child().get_first_child().get_label()=="Cancel")
        verification = form.get_last_child().get_prev_sibling().get_prev_sibling()
        name.set_text("🌍")
    },
    function() {
        save.emit("clicked")
        assert(sent == null && form.get_sensitive())
    },
    function() {
        name.set_text("  🌏🌍  ")
    },
    function() {
        verification.set_selected(2)
    },
    function() {
        save.emit("clicked")
        assert(sent.len() == 2 && sent.name == "🌏🌍" && sent.verification_level == 2)
        assert(!form.get_sensitive())
    },
    function() {
        finish("Test error")
        assert(dialog.get_visible() && form.get_sensitive() && name.get_text() == "  🌏🌍  ")
    },
    function() {
        save.emit("clicked")
    },
    function() {
        finish(null)
    },
    function() {
        assert(!dialog.get_visible())
        sent = null
        sidebar.edit_server_btn.emit("clicked")
        form = dialog.get_child()
        icon_buttons = form.get_first_child().get_next_sibling().get_next_sibling().get_next_sibling().get_last_child().get_first_child()
        assert(icon_buttons.get_first_child().get_label()=="Upload Icon")
        icon_buttons.get_first_child().emit("clicked")
    },
    function() {
        assert(icon_buttons.get_last_child().get_visible() && sent==null)
        form.get_last_child().get_last_child().emit("clicked")
        assert(sent.len()==1 && sent.icon.find("data:image/png;base64,")==0)
        local png=GLib.base64_decode(sent.icon.slice(22))
        local texture=Gdk.Texture.new_from_bytes(GLib.Bytes.new(png))
        assert(texture.get_width()==256 && texture.get_height()==256)
        finish(null)
        sent = null
        guild.icon <- "fixture"
        foreach (size in [64,128]) media.textures[media.guild_icon_url(guild,size)] <- texture
        state.bus.emit("guilds_updated", "100")
        sidebar.edit_server_btn.emit("clicked")
        form = dialog.get_child()
        icon_buttons = form.get_first_child().get_next_sibling().get_next_sibling().get_next_sibling().get_last_child().get_first_child()
        assert(icon_buttons.get_first_child().get_label()=="Change Icon")
        icon_buttons.get_first_child().emit("clicked")
    },
    function() {
        assert(rail.item_widgets["100"].btn.get_child().get_paintable()!=null)
        icon_buttons.get_last_child().emit("clicked")
        assert(!icon_buttons.get_last_child().get_visible())
        icon_buttons.get_first_child().get_next_sibling().emit("clicked")
        assert(sent==null && icon_buttons.get_last_child().get_visible())
        form.get_last_child().get_last_child().emit("clicked")
        assert(sent.len()==1 && sent.icon==null)
        finish(null)
        icon_buttons=null
        guild.icon=null
        state.bus.emit("guilds_updated","100")
        state.upsert_member("100", {user = state.me, roles = []})
        state.permissions_changed("100")
    },
    function() {
        assert(!sidebar.edit_server_btn.get_visible() && !chat.edit_ch_btn.get_visible())
        state.select_guild(null)
        sidebar.refresh()
        assert(!sidebar.edit_server_btn.get_visible())
    },
    function() {
        // Rapid switching must cancel unfinished work, including old channel batches.
        state.upsert_channel({id="900", guild_id="100", name="other", type=0, parent_id="310"})
        local batch = []
        for (local i=0; i<60; i++) batch.append({
            id=(1000+i).tostring(), channel_id="900", author=state.me, content="row "+i,
            timestamp="2025-01-01T00:00:00+00:00"
        })
        state.set_channel_messages("900", batch)
        state.select_guild("100")
        state.select_channel("900")
        state.select_channel("300")
    },
    function() {
        assert(chat.feed_channel == "300" && chat.feed_messages.len() == 1)
        local first = chat.msg_box.get_first_child()
        if (first.get_next_sibling() == null || first.get_next_sibling().get_next_sibling() != null)
            throw "Expected one date divider and one message"
        first.add_css_class("test-retained")
        state.bus.emit("messages_reloaded", "300")
        assert(chat.msg_box.get_first_child().has_css_class("test-retained"))
        local item = rail.item_widgets["100"]
        local msg = {id="5000", guild_id="100", channel_id="900", author={id="22", username="B"},
                     content="other channel", mentions=[state.me]}
        state.append_message(msg)
        state.bus.emit("message_created", msg)
        assert(item.badge.get_visible() && chat.msg_box.get_first_child().has_css_class("test-retained"))
        local row = sidebar.channel_rows["300"].btn
        state.select_channel("900")
        assert(!item.badge.get_visible() && !row.has_css_class("active"))
        assert(sidebar.channel_rows["300"].btn == row && sidebar.channel_rows["900"].btn.has_css_class("active"))
        state.select_channel("300")
    },
    function() {
        // Mixed fonts in grouped rows used to trigger a GtkBox minimum-width
        // critical when the newly selected feed was measured at its minimum.
        state.upsert_guild({id="800", name="Second", channels=[{id="810", name="chat", type=0}]})
        local rows = []
        foreach (i, body in ["First", " 😂wow\t", "lol**hello** 👩‍💻 ❤️ how is everythingi'm",
                             "https://example.org/`code`", "<@10>CAPS https://example.com/fooooooo| wow"]) {
            rows.append({id=(2000+i).tostring(), channel_id="810", guild_id="800", author=state.me,
                content=body, timestamp="2025-01-01T00:00:00+00:00"})
        }
        state.set_channel_messages("810", rows)
        chat.set_composer_text(":fire")
        state.select_guild("800")
        state.select_channel("810")
        assert(!chat.suggestions.get_visible())
    },
    function() {
        assert(chat.feed_channel == "810")
        local count = 0
        for (local row = chat.msg_box.get_first_child(); row != null; row = row.get_next_sibling()) {
            local width = row.measure(Gtk.Orientation.horizontal, -1)[0]
            assert(row.measure(Gtk.Orientation.vertical, width)[0] > 0)
            count++
        }
        assert(count == 6)
        state.relationships["811"] <- {type=2}
        local rows = []
        foreach (i, content in ["😸 **start**", "hidden text", "a <:PiWave:42> https://example.org",
                                "line one\nend here"]) {
            rows.insert(0, {id=(2100+i).tostring(), channel_id="810", guild_id="800", content=content,
                author=i==1 ? {id="811", username="Blocked"} : state.me})
        }
        state.set_channel_messages("810", rows)
        chat.refresh_messages(true)
    },
    function() {
        // Drag between character boundaries in separate widgets in both directions.
        local point = function(id, prefix) {
            local body = chat.feed_bodies[id]
            local rect = body.get_layout().index_to_pos(prefix.len())
            local pos = body.get_layout_offsets()
            return body.translate_coordinates(chat.scroll, pos[0] + rect.x.tofloat() / Pango.SCALE,
                pos[1] + (rect.y + rect.height / 2).tofloat() / Pango.SCALE)
        }
        local start = point("2100", "😸 "), end = point("2103", "line one\nend")
        local first = chat.feed_bodies["2100"]
        local rich = chat.feed_bodies["2102"]
        local buf = rich.get_buffer()
        local click_away = function() { chat.selection.click.emit("pressed", 1, 0.0, 0.0) }
        local escape = function() { return chat.selection.keys.emit("key-pressed", Gdk.KEY_Escape, 9, 0) }

        // A single message uses GTK's selection, with no feed highlights.
        first.grab_focus()
        first.select_region(2, 5)
        click_away()
        local bounds = first.get_selection_bounds()
        assert(bounds[0] == bounds[1])
        first.select_region(2, 5)
        assert(escape())
        bounds = first.get_selection_bounds()
        assert(bounds[0] == bounds[1] && !escape())
        rich.grab_focus()
        buf.select_range(buf.get_start_iter(), buf.get_end_iter())
        click_away()
        assert(!buf.get_has_selection())
        buf.select_range(buf.get_start_iter(), buf.get_end_iter())
        assert(escape() && !buf.get_has_selection())

        local select = function(a, b) {
            local drag = chat.selection.drag
            drag.emit("drag-begin", a[0], a[1])
            drag.emit("drag-update", b[0]-a[0], b[1]-a[1])
            drag.emit("drag-end", b[0]-a[0], b[1]-a[1])
        }
        local expected = "start\na :PiWave: https://example.org\nline one\nend"
        select(start, end)
        assert(chat.selection.text() == expected, chat.selection.text())
        click_away()
        assert(first.get_attributes() == null && !chat.selection.selected.len())
        select(start, end)
        assert(escape() && !chat.selection.selected.len())
        select(end, start)
        assert(chat.selection.text() == expected)
        assert(first.get_attributes() != null)
        state.select_guild("100")
        state.select_channel("300")
        assert(first.get_attributes() == null && !chat.selection.selected.len())
        delete state.relationships["811"]
    },
    function() {
        assert(chat.msg_box.get_first_child().has_css_class("test-retained"))
        // Simulate a short SQLite preview followed by the larger REST page.
        for (local i=0; i<50; i++) history.append({
            id=(9000-i).tostring(), channel_id="900", author=state.me, content="history "+i+"\nsecond line\nthird line",
            timestamp="2025-01-02T00:00:00+00:00"
        })
        state.set_channel_messages("900", history.slice(0, Chat.PAGE_SIZE))
        state.select_channel("900")
        chat.msg_box.get_last_child().add_css_class("newest-row")
        state.mode = "connected"
        assert(!state.history_is_current("900"))
        state.set_channel_messages("900", history)
        state.bus.emit("messages_reloaded", "900")
        assert(state.history_is_current("900"))
    },
    function() {
        assert(chat.feed_first == 50 - Chat.PAGE_SIZE && chat.feed_messages.top().id == "9000")
        assert(chat.msg_box.get_last_child().has_css_class("newest-row"))
        local adj = chat.scroll.get_vadjustment()
        anchor = adj.get_upper() - 20
        adj.set_value(20)
    },
    function() {
        assert(chat.feed_first == 50 - 2 * Chat.PAGE_SIZE, "Wrong number of messages prepended")
        local adj = chat.scroll.get_vadjustment()
        assert(abs(adj.get_upper() - adj.get_value() - anchor) < 2, "History shifted by "+(adj.get_upper()-adj.get_value()-anchor))
        anchor=adj.get_value()
        local other={id="9100",channel_id="900",author={id="99",username="Friend"},content="Incoming"}
        state.append_message(other)
        state.bus.emit("message_created",other)
    },
    function() {
        local adj=chat.scroll.get_vadjustment()
        assert(abs(adj.get_value()-anchor)<2 && !chat.follow_latest)
        local mine={id="9101",channel_id="900",author=state.me,content="Sent"}
        state.append_message(mine)
        state.bus.emit("message_created",mine)
    },
    function() {
        local adj=chat.scroll.get_vadjustment()
        assert(abs(adj.get_upper()-adj.get_page_size()-adj.get_value())<2)
        state.bus.emit("message_updated",state.update_message({id="9101",content="Sent\nwith an embed"}))
    },
    function() {
        chat.msg_box.get_last_child().set_size_request(-1,350)
    },
    function() {
        local adj=chat.scroll.get_vadjustment()
        assert(abs(adj.get_upper()-adj.get_page_size()-adj.get_value())<2)
        local last=chat.msg_box.get_last_child()
        local pos=last.translate_coordinates(chat.scroll,0,last.get_height())
        assert(pos[pos.len()-1] <= chat.scroll.get_height(), "The newest message is clipped")
        state.delete_message("900","9101")
        state.delete_message("900","9100")
        chat.refresh_messages(true)
        chat.msg_box.get_last_child().add_css_class("newest-row")
    },
    function() {
        state.select_channel("300")
        local incoming = {id="9001", channel_id="900", author=state.me, content="new while away", timestamp="2025-01-02T00:00:01+00:00"}
        state.append_message(incoming)
        state.bus.emit("message_created", incoming)
        state.select_channel("900")
        assert(chat.feed_messages.top().id == "9001" && state.history_is_current("900"))
        assert(chat.msg_box.get_last_child().get_prev_sibling().has_css_class("newest-row"))
        state.select_channel("300")
        local edited = state.update_message({id="9001", content="changed while away"})
        state.bus.emit("message_updated", edited)
        state.select_channel("900")
        assert(chat.feed_messages.top().content == "changed while away")
        assert(!chat.msg_box.get_last_child().get_prev_sibling().has_css_class("newest-row"))
        state.select_channel("300")
        state.delete_message("900", "9001")
        state.bus.emit("message_deleted", {channel_id="900", id="9001"})
        state.select_channel("900")
        assert(chat.feed_messages.top().id == "9000")
        state.history_checked["900"].at -= 61000000
        assert(!state.history_is_current("900"))
        state.guilds["100"].owner_id = "10"
        state.upsert_member("100", {user={id="99", username="Friend"}, roles=["200"]})
        state.roles["100"]["201"] <- {id="201",name="Trial",permissions="0",position=1}
        actions.member_action <- function(gid, uid, op, value=null, done=null) {
            member_request = [gid, uid, op, value]
            if (done != null) done(null)
        }
        members.refresh()
    },
    function() {
        local row = members.list_box.get_last_child()
        member_pop = Menu.open(row, state, media, actions, "100", "99")
    },
    function() {
        assert(member_pop.get_visible())
        local list = member_pop.get_child().get_child().get_child()
        local entries = {}
        for (local b=list.get_first_child(); b!=null; b=b.get_next_sibling()) {
            if (b.get_first_child()!=null) entries[b.get_first_child().get_label()] <- b
        }
        foreach (label in ["Profile","Message","Start Voice Call","Change Nickname","Server Roles",
            "Invite to Server","Add Friend","Ignore","Block","Kick","Ban"]) assert(label in entries)
        entries["Start Voice Call"].emit("clicked")
        assert(member_request[1]=="99" && member_request[2]=="call")
        dialog = Menu.roles(win, state, actions, "100", "99")
    },
    function() {
        assert(dialog.get_visible())
        dialog.close()
        dialog = Menu.invite(win, state, actions, "100", "99")
    },
    function() {
        dialog.close()
        dialog = Menu.confirm(win, "Server Nickname", "Name", "Change nickname", "Save",
            function(text, done) { actions.member_action("100","10","nick",text,done) }, "Original")
    },
    function() {
        form = dialog.get_child()
        form.get_first_child().get_next_sibling().get_next_sibling().set_text("New Nick")
        form.get_last_child().get_last_child().emit("clicked")
        assert(member_request[1]=="10" && member_request[3]=="New Nick")
        state.select_channel("300")
        local msg = {id="12345",channel_id="300",author=state.users["99"],content="Hidden test"}
        state.append_message(msg)
        state.update_relationship({id="99",user_ignored=true})
        assert(chat.msg_box.get_last_child().get_first_child().get_label()=="Ignored message · Show")
        chat.msg_box.get_last_child().get_first_child().emit("clicked")
        state.upsert_channel({id="789", type=1, recipients=[state.users["99"]]})
        state.select_guild(null)
        state.select_channel("789")
        sidebar.refresh()
    },
    function() {
        local btn = sidebar.channel_rows["789"].btn
        right_click(btn)
        assert(sidebar.dm_menu != null && sidebar.dm_menu.get_visible())
    },
    function() {
        local list = sidebar.dm_menu.get_child().get_child().get_child()
        local entries = {}
        for (local b=list.get_first_child(); b!=null; b=b.get_next_sibling())
            if (b.get_first_child()!=null) entries[b.get_first_child().get_label()] <- b
        assert("Profile" in entries && "Message" in entries && "Unignore" in entries)
        assert(!("Kick" in entries) && !("Server Roles" in entries))
        entries["Start Voice Call"].emit("clicked")
        assert(member_request[0]==null && member_request[1]=="99" && member_request[2]=="call")
    },
    function() {
        state.guild_settings["800"] <- {muted=true, message_notifications=1}
        rail.refresh()
    },
    function() { right_click(rail.item_widgets["800"].btn) },
    function() {
        local entries = server_entries()
        foreach (label in ["Mark As Read", "Invite to Server", "Unmute Server", "Notification Settings",
            "Hide Muted Channels", "Show All Channels", "Privacy Settings", "Edit Per-server Profile",
            "Move to...", "Report Server", "Leave Server", "Copy Server Info"]) assert(label in entries)
        assert(entries["Show All Channels"].get_child().get_last_child().get_active())
        assert(!entries["Hide Muted Channels"].get_child().get_last_child().get_active())
        assert(state.selected_guild_id==null && state.selected_channel_id=="789")
        rail.refresh()
        entries["Notification Settings"].emit("clicked")
    },
    function() {
        local entries = server_entries()
        assert(entries["Only @mentions"].get_child().get_last_child().get_active())
        entries["‹  Notification Settings"].emit("clicked")
    },
    function() { server_entries()["Move to..."].emit("clicked") },
    function() {
        server_entries()["Folder"].emit("clicked")
        assert(server_request[0]=="800" && server_request[1]=="move" && server_request[2]=="42")
    },
    function() { right_click(rail.item_widgets["800"].btn) },
    function() {
        server_entries()["Hide Muted Channels"].emit("clicked")
        assert(server_request[0]=="800" && server_request[2].hide_muted_channels)
        dialog = ServerMenu.preferences(win, actions, "800", "Second", "profile")
    },
    function() {
        local panel = dialog.get_child()
        panel.get_first_child().get_next_sibling().get_next_sibling().get_next_sibling().set_text("Changed")
        panel.get_last_child().emit("clicked")
        assert(server_request[1]=="profile" && server_request[2].nick=="Changed" && server_request[2].len()==1)
        dialog = ServerMenu.preferences(win, actions, "800", "Second", "privacy")
    },
    function() {
        dialog.get_child().get_last_child().get_prev_sibling().set_active(false)
        dialog.get_child().get_last_child().emit("clicked")
        assert(server_request[1]=="privacy" && server_request[2]==false)
        local fake = Voice.VoiceManager(state, {}, function(report) {
            return {
                connect=function(opts) {
                    assert(opts.audio_tools && !("token" in opts))
                    if (opts.get("test",false)) {
                        assert(opts.input_device=="virtual" && opts.input_gain==135)
                        report({mic={peak=-9,rms=-14,rate=0,sent=0,source="Virtual Input"}})
                    } else report({devices=[{id="virtual",name="Virtual Input"}]})
                },
                close=function() {}
            }
        })
        dialog = AudioPanel.open(win, fake)
    },
    function() {
        local box=dialog.get_child(), mode=box.get_first_child()
        mode.get_first_child().set_active(true)
        mode.get_last_child().set_selected(1)
        assert(state.config.push_to_talk && state.config.ptt_key=="F4")
        local choices=mode.get_next_sibling().get_next_sibling().get_next_sibling().get_next_sibling()
        choices.get_first_child().set_selected(1)
        choices.get_next_sibling().get_next_sibling().set_value(135)
        assert(state.config.input_device=="virtual" && state.config.input_gain==135)
        local test=box.get_last_child()
        test.emit("clicked")
        local meter=test.get_prev_sibling().get_prev_sibling().get_prev_sibling().get_prev_sibling().get_prev_sibling()
        assert(meter.get_fraction()>0.84 && meter.get_prev_sibling().get_label()=="Virtual Input")
        test.emit("clicked")
        assert(meter.get_fraction()==0)
        dialog.close()
        state.select_guild("800")
        state.select_channel("810")
        state.roster = {gid="800",cid="810",id=null,bot=false,synced=false,slots=[],
                        next_page=0,total=0,pending=0,failed=false}
        actions.more_members <- function() {roster_page(state.roster.next_page)}
        roster_page(0)
        members.refresh()
    },
    function() {
        assert(members.shown.len()==100 && members.footer.get_sensitive())
        assert(members.shown["#0"].item=="ONLINE — 70")
        assert(members.shown["#71"].item=="OFFLINE — 160")
        Roster.update(state,{guild_id="800",id="everyone",member_count=230,
            groups=[{id="online"},{id="offline",count=null}],ops=[]})
        members.refresh()
        assert(members.shown["#0"].item=="ONLINE" && members.shown["#71"].item=="OFFLINE")
        assert(state.roster.total==232)
    },
    function() {
        roster_first=members.shown["6001"].widget
        members.adjustment.set_value(members.adjustment.get_upper())
        assert(state.roster.next_page==200)
        members.refresh()
    },
    function() {
        assert(members.shown.len()==200 && members.shown["6001"].widget==roster_first)
        members.adjustment.set_value(members.adjustment.get_upper())
        assert(state.roster.next_page==300)
        members.refresh()
    },
    function() {
        assert(members.shown.len()==232 && members.footer==null)
        assert(members.list_box.get_last_child().get_child().get_last_child().get_first_child().get_label()=="Person231")
        members.adjustment.set_value(members.adjustment.get_upper())
    },
    function() {
        right_click(members.shown["6231"].widget)
        assert(members.menu!=null && members.menu.get_visible())
        members.menu.popdown()
    },
    function() {
        state.guilds["100"].owner_id = state.me.id
        actions.open_edit_guild("100")
    },
    function() {
        form = dialog.get_child()
        local remove = form.get_last_child().get_first_child()
        assert(remove.get_label()=="Delete Server…")
        remove.emit("clicked")
        dialog.get_child().get_last_child().get_first_child().emit("clicked")
        assert(dialog.get_child().get_last_child().get_first_child().get_label()=="Delete Server…")
        remove.emit("clicked")
        local buttons=dialog.get_child().get_last_child()
        local confirm=buttons.get_last_child()
        local entry=buttons.get_prev_sibling().get_prev_sibling()
        entry.set_text("wrong")
        assert(!confirm.get_sensitive())
        confirm.emit("clicked")
        assert(delete_calls==0)
        entry.set_text(state.guilds["100"].name)
        assert(confirm.get_sensitive())
        confirm.emit("clicked")
        confirm.emit("clicked")
        assert(delete_calls==1 && !dialog.get_child().get_sensitive())
        assert(server_request[0]=="100" && server_request[1]=="delete")
        assert(server_request[2].name==state.guilds["100"].name)
        delete_done("Test failure",null)
        assert(buttons.get_prev_sibling().get_visible() && dialog.get_child().get_sensitive())
        confirm.emit("clicked")
        assert(delete_calls==2)
        delete_done(null,null)
        assert(!dialog.get_visible())
    },
    function() {
        state.reset_data()
        assert(chat.recent_feeds.len() == 0 && chat.feed_channel == null)
    },
    function() { win.close(); loop.quit() }
]
local failure = null
sqgi.timeout_add(100, function() {
    try {
        if (icon_buttons != null && !icon_buttons.get_sensitive() && ++icon_waits<50) return true
        if (state.roster != null && members.rendering && ++member_waits < 80) return true
        if (viewer != null && saved == null && save_waits++ < 50) return true
        // The mixed-font server switch also renders in batches before the history fixture.
        if (chat.feed_busy || (history.len() > 0 && (chat.pin_bottom || chat.prepend_height != null))) {
            if (++feed_waits > 50) throw "Chat feed did not settle"
            return true
        }
        feed_waits = 0
        steps.remove(0)()
    } catch (e) {
        print("GTK test steps remaining: " + steps.len() + "\n")
        failure = e
        loop.quit()
        return false
    }
    return steps.len() > 0
})
loop.run()
if (failure != null) throw failure
print("GTK smoke test passed\n")
