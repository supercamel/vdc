// Use the real message row and REST path builder without contacting Discord.
local GLib = import("GLib")
local Gtk = import("Gtk", "4.0")
local Adw = import("Adw", "1")
local State = import("../src/state.nut")
local Rest = import("../src/rest.nut")
local Gateway = import("../src/gateway.nut")
local Row = import("../src/ui/message_row.nut")

Adw.init()
GLib.log_set_always_fatal(GLib.LogLevelFlags.level_critical | GLib.LogLevelFlags.level_warning)
local loop = GLib.MainLoop.new(null, false)
function wait(ms = 260) {
    sqgi.timeout_add(ms, function() { loop.quit(); return false })
    loop.run()
}
function motion(button) {
    local controllers = button.observe_controllers()
    for (local i = 0; i < controllers.get_n_items(); i++) {
        local c = controllers.get_item(i)
        try { c.contains_pointer(); return c } catch (e) {}
    }
    throw "Missing reaction hover handler"
}

local requests = [], fail = false
class OfflineRest extends Rest.DiscordRest {
    async function request(method, path) {
        requests.append(method + " " + path)
        if (fail) throw "Offline"
        if (path.find("type=1") != null) return [{id="2", username="two"}, {id="3", username="three"}]
        local users = [{id="1", username="one"}, {id="2", global_name="A & B", username="two"}]
        if (path.find("cheer") == null)
            for (local i = 3; i <= 10; i++) users.append({id=i.tostring(), username="User"+i})
        return users
    }
}
local rest = OfflineRest(), toggled = null
local actions = {
    fetch_reaction_users = function(msg, emoji, reaction, limit, done) {
        rest.get_reaction_users(msg.channel_id, msg.id, emoji, reaction, limit)
            .then(done).catch(function(e) { done(null) })
    },
    toggle_reaction = function(msg, emoji, name, id, mine) { toggled = [emoji, mine] }
}
local state = State.AppState({compact_mode=false})
state.upsert_member("7", {user={id="1", username="one"}, nick="Server nick"})
local custom = {name="cheer", id="123"}
local msg = {id="9", channel_id="8", guild_id="7", reactions=[
    {emoji={name="👍"}, count=12, me=true}, {emoji=custom, count=2}
]}
state.append_message(msg)
local gateway = Gateway.DiscordGateway(state)
local event = {message_id="9", channel_id="8", emoji=custom, user_id="2", burst=true}
gateway._handle_dispatch("MESSAGE_REACTION_ADD", event)
event.user_id = "3"
gateway._handle_dispatch("MESSAGE_REACTION_ADD", event)
assert(msg.reactions[1].count_details.burst == 2 && msg.reactions[1].count == 4)
local media = {emoji_url=@(id) id, load_texture=function(url, done) { done(null) }}
local win = Gtk.Window.new()
local row = Row.build_message_row(msg, true, state, media, actions, win, {})
win.set_child(row)
win.present()
wait(100)
local column = row.get_child().get_last_child().get_child_at(1, 0)
local first = column.get_last_child().get_first_child().get_first_child()
local second = first.get_next_sibling()
assert(!second.get_child().get_first_child().get_has_tooltip())
local a = motion(first), b = motion(second)
a.emit("enter", 1.0, 1.0)
a.emit("leave")
b.emit("enter", 1.0, 1.0)
second.set_visible(false)
wait()
assert(!requests.len())
second.set_visible(true)
a.emit("enter", 1.0, 1.0)
wait()
local prefix = "GET /channels/8/messages/9/reactions/"
assert(requests.len() == 1 && requests[0] == prefix + "%F0%9F%91%8D?limit=10&type=0")
assert(first.get_tooltip_text().find("Server nick\nA & B\nUser3") != null)
assert(first.get_tooltip_text().find("User10\n+2 more") != null)
a.emit("leave")
a.emit("enter", 1.0, 1.0)
first.emit("clicked")
assert(toggled[0] == "👍" && toggled[1])
fail = true
b.emit("enter", 1.0, 1.0)
wait()
assert(requests.len() == 2 && second.get_tooltip_text().find("Couldn't load") != null)
b.emit("leave")
fail = false
b.emit("enter", 1.0, 1.0)
wait()
assert(requests[2] == prefix + "cheer%3A123?limit=10&type=0")
assert(requests[3] == prefix + "cheer%3A123?limit=10&type=1")
assert(second.get_tooltip_text() == "Reacted with :cheer:\nServer nick\nA & B\nthree")
second.emit("clicked")
assert(toggled[0] == "cheer:123" && !toggled[1])
gateway._handle_dispatch("MESSAGE_REACTION_REMOVE", event)
assert(msg.reactions[1].count_details.burst == 1 && msg.reactions[1].count == 3)
win.close()
print("Reaction hover, names, super reactions, retry and clicks passed\n")
