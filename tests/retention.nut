// Check actual GTK object lifetimes, independent of allocator and GPU caches.
local Gtk = import("Gtk", "4.0")
local Adw = import("Adw", "1")
local State = import("../src/state.nut")
local Config = import("../src/config.nut")
local Media = import("../src/media.nut")
local Chat = import("../src/ui/chat_view.nut")
local Sidebar = import("../src/ui/channel_sidebar.nut")
local Player = import("../src/ui/media_player.nut")
local Gif = import("../src/ui/gif_view.nut")
local W = import("../src/ui/widgets.nut")

Adw.init()
local state = State.AppState(Config.default_config())
local media = Media.MediaCache()
local win = Gtk.Window.new()
local replied = null
local actions = {start_reply=function(msg) { replied=msg.id }}
local chat = Chat.ChatView(state, media, actions, win)
local user = {id="2", username="Friend"}
state.upsert_guild({id="1", name="Test"})
state.select_guild("1")
foreach (cid in ["10","11","12","13","14"]) {
    state.upsert_channel({id=cid, type=0, guild_id="1", name="test"})
    state.set_channel_messages(cid, [{id="9"+cid, channel_id=cid, guild_id="1",
        author=user, content="hello", reactions=[{emoji={name="👍"}, count=1}]}])
}

function watch_row() {
    local row = chat.msg_box.get_last_child()
    local grid = row.get_child().get_last_child()
    local avatar = grid.get_child_at(0,0)
    local column = grid.get_child_at(1,0)
    local name = column.get_first_child().get_first_child()
    local pill = column.get_last_child().get_first_child().get_first_child()
    local controllers = row.observe_controllers()
    for (local i=0; i<controllers.get_n_items(); i++) {
        local controller = controllers.get_item(i)
        try { controller.contains_pointer() } catch (e) { continue }
        controller.emit("enter", 1.0, 1.0)
        local bar = row.get_last_child()
        assert(bar.has_css_class("msg-actions") && bar.get_visible())
        bar.get_first_child().get_next_sibling().emit("clicked")
        controller.emit("leave")
        assert(!bar.get_visible())
        return [W.weak_object(row), W.weak_object(avatar), W.weak_object(name),
            W.weak_object(name.get_child()), W.weak_object(pill), W.weak_object(bar.get_first_child())]
    }
    throw "Missing message hover controller"
}

state.select_channel("10")
local old = watch_row()
assert(replied == "910")
foreach (cid in ["11","12","13"]) state.select_channel(cid)
collectgarbage()
foreach (get_widget in old) assert(get_widget() != null)
state.select_channel("14")
collectgarbage()
foreach (get_widget in old) assert(get_widget() == null)

state.select_guild(null)
state.upsert_channel({id="20", type=1, recipients=[user]})
local sidebar = Sidebar.ChannelSidebar(state, media, actions)
sidebar.refresh()
for (local i=0; i<10; i++) {
    local previous = W.weak_object(sidebar.channel_rows["20"].btn)
    sidebar.refresh()
    assert(previous() == null)
}

// An evicted row can disappear while an attachment is downloading.
local pending = []
function discard_players() {
    local loader = {download_file=function(url, ext, done) { pending.append(done) }}
    local audio = Player.build_audio_player("offline", "test.ogg", 0, loader)
    local video = Player.build_video_player("offline", "test.webm", 0, loader, win)
    local gif = Gif.inline_gif(loader, win, "offline.gif")
    local play = audio.get_last_child().get_first_child()
    play.emit("clicked")
    video.get_first_child().get_last_child().get_prev_sibling().emit("clicked")
    return [W.weak_object(play), W.weak_object(video), W.weak_object(gif.get_child())]
}
local players = discard_players()
assert(pending.len() == 2)
collectgarbage()
foreach (get_widget in players) assert(get_widget() == null)
foreach (done in pending) done(null, "offline")

// Use stand-in dimensions so testing the budget doesn't allocate 32 MiB.
local half = {get_width=@() 2048, get_height=@() 2048}
media._remember_texture("one", half)
media._remember_texture("two", half)
local hit = null
media.load_texture("one", function(tex) { hit=tex })
assert(hit == half)
media._remember_texture("three", half)
assert("one" in media.textures && !("two" in media.textures) && "three" in media.textures)
media._remember_texture("oversized", {get_width=@() 4096, get_height=@() 4096})
assert(!("oversized" in media.textures) && media.textures.len() == 2)
local small = {get_width=@() 32, get_height=@() 32}
for (local i=0; i<520; i++) media._remember_texture(i.tostring(), small)
assert(media.textures.len() == 512 && media.texture_bytes == 512 * 32 * 32 * 4)
win.destroy()
print("Message and DM widget lifetimes and texture cache limits passed\n")
