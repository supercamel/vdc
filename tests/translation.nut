// Exercise both inline controls offline with real GTK widgets and an in-memory profile.
local GLib = import("GLib")
local Gtk = import("Gtk", "4.0")
local Adw = import("Adw", "1")
local Translation = import("../src/translation.nut")
// Match startup order. The icon editor also defines a helper named prepare.
import("../src/ui/server_icon.nut")
local Chat = import("../src/ui/chat_view.nut")
local Config = import("../src/config.nut")
local Media = import("../src/media.nut")
local State = import("../src/state.nut")
local Storage = import("../src/storage.nut")
local Theme = import("../src/theme.nut")
local W = import("../src/ui/widgets.nut")

local original = "Hi <@123> @guest <#12> #chat <:Wave:47> :wave: https://example.org/a?x=y `code` " +
    "```js\nalert(1)\n``` [[0]] 😸"
local input = Translation.prepare(original)
assert(input.query == "Hi [[0]] [[1]] [[2]] [[3]] [[4]] [[5]] [[6]] [[7]] [[8]] [[9]] 😸")
local decoded = Translation.decode({src="en", sentences=[{trans="Salut "}, {trans=input.query.slice(3)}]}, input.saved)
assert(decoded.source == "en" && decoded.text == "Salut " + original.slice(3))
foreach (invalid in [null, {}, {sentences=[]}, {sentences=[{}]}, {sentences=[{trans="missing"}]},
        {sentences=[{trans=input.query + " [[0]]"}]}]) {
    local rejected = false
    try { Translation.decode(invalid, input.saved) } catch (e) { rejected = true }
    assert(rejected)
}

Adw.init()
GLib.log_set_always_fatal(GLib.LogLevelFlags.level_critical | GLib.LogLevelFlags.level_warning)
local loop = GLib.MainLoop.new(null, false)
function wait() {
    sqgi.timeout_add(100, function() { loop.quit(); return false })
    loop.run()
}
local db = Storage.LocalStorage(":memory:")
local state = State.AppState(Config.default_config(), db)
Theme.apply_theme(state.config.theme)
local requests = [], sent = null, fail = false
// VDC passes the function to actions without its module as the receiver.
local translate = Translation.translate
local request = async function(query, source, target) {
    requests.append([query, source, target])
    await sqgi.sleep(15)
    if (fail) throw "Offline"
    if (target == "zh-TW") return {sentences=[{trans="你好 😸"}], src="en"}
    return {sentences=[{trans="Hello <world>"}], src="es"}
}
local actions = {
    save_translation_languages = function() { db.save_settings(state.config) },
    send_typing = function() {},
    submit_message = function(text) { sent = text },
    translate = function(text, source, target) {
        return translate(text, source, target, request)
    }
}
local win = Gtk.Window.new()
win.set_default_size(570, 450)
local chat = Chat.ChatView(state, Media.MediaCache(), actions, win)
win.set_child(chat.root)
state.me = {id="1", username="Me"}
local user = {id="2", username="Friend"}
foreach (cid in ["10", "11"]) state.upsert_channel({id=cid, type=1, recipients=[user]})
local msg = {id="90", channel_id="10", author=user, content="Hola mundo"}
state.set_channel_messages("10", [msg])
state.select_channel("10")
win.present()
wait()

function open_bar(button, anchor) {
    button.emit("clicked")
    local panel = anchor.get_next_sibling()
    assert(panel.has_css_class("translation-bar"))
    local line = panel.get_first_child(), controls = line.get_first_child()
    return {panel=panel, source=controls.get_first_child(), target=controls.get_last_child().get_prev_sibling(),
        run=controls.get_last_child(), output=panel.get_last_child(), close=line.get_last_child(),
        summary=controls.get_next_sibling()}
}
function choose(dropdown, name) {
    local model = dropdown.get_model()
    for (local i=0; i<model.get_n_items(); i++) {
        if (model.get_string(i) == name) { dropdown.set_selected(i); return }
    }
    throw "Missing language " + name
}
function draft() { return open_bar(chat.translate_btn, chat.suggestions) }
assert(!chat.translate_btn.get_visible())
chat.set_composer_text("Hello 😸")
assert(chat.translate_btn.get_visible())
state.replying_to = msg
state.pending_files = ["example.txt"]
local bar = draft()
choose(bar.target, "Chinese (Traditional)")
assert(!requests.len() && bar.source.get_selected() == 0)
bar.run.emit("clicked")
assert(!chat.send_btn.get_sensitive())
chat._submit_composer()
wait()
assert(chat.send_btn.get_sensitive())
assert(requests.len() == 1, bar.output.get_text())
assert(requests[0].join("/") == "Hello 😸/auto/zh-TW")
assert(chat._get_composer_text() == "你好 😸" && db.get_draft("10") == "你好 😸")
assert(sent == null && state.replying_to == msg && state.pending_files.len() == 1)
assert(bar.panel.get_parent() == null)
chat.text_buf.undo()
assert(chat._get_composer_text() == "Hello 😸")
bar = draft()
assert(bar.target.get_selected_item().get_string() == "Chinese (Traditional)")
fail = true
bar.run.emit("clicked")
wait()
assert(bar.output.get_text() == "Offline" && chat._get_composer_text() == "Hello 😸")
fail = false
bar.run.emit("clicked")
chat.set_composer_text("A newer draft")
assert(chat.send_btn.get_sensitive())
wait()
assert(chat._get_composer_text() == "A newer draft")
bar = draft()
bar.run.emit("clicked")
state.select_channel("11")
wait()
assert(chat._get_composer_text() == "" && db.get_draft("10") == "A newer draft")
state.select_channel("10")
wait()

local row = chat.msg_box.get_last_child()
local controllers = row.observe_controllers()
for (local i=0; i<controllers.get_n_items(); i++) {
    local controller = controllers.get_item(i)
    try { controller.contains_pointer() } catch (e) { continue }
    controller.emit("enter", 1.0, 1.0)
}
local button = row.get_last_child().get_last_child()
assert(button.get_tooltip_text() == "Translate message")
local body = chat.feed_bodies["90"]
bar = open_bar(button, body)
assert(bar.source.get_selected() == 0 && bar.target.get_selected_item().get_string() == "English")
bar.run.emit("clicked")
wait()
assert(requests.top().join("/") == "Hola mundo/auto/en")
assert(bar.summary.get_visible() && bar.summary.get_child().get_text().find("Spanish → English") == 0)
assert(bar.output.get_text() == "Hello <world>" && bar.output.get_selectable())
assert(msg.content == "Hola mundo" && body.get_text() == msg.content && sent == null)
assert(chat._get_composer_text() == "A newer draft")
bar.summary.emit("clicked")
choose(bar.source, "Spanish")
bar.close.emit("clicked")
bar = open_bar(button, body)
assert(bar.source.get_selected_item().get_string() == "Spanish")
local saved = db.load_settings(Config.default_config())
assert(saved.message_translation.source == "es" && saved.message_translation.target == "en")
assert(saved.draft_translation.source == "auto" && saved.draft_translation.target == "zh-TW")
choose(bar.source, "Auto")
assert(db.load_settings(Config.default_config()).message_translation.source == "auto")
local old = W.weak_object(bar.panel)
bar.run.emit("clicked")
bar.close.emit("clicked")
bar = null
wait()
collectgarbage()
assert(old() == null && msg.content == "Hola mundo")
win.destroy()
db.close()
print("Inline translation, protected text, undo, stale results and saved language pairs passed\n")
