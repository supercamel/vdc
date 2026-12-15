// Exercise both layouts on a private display with no Discord connection.
local GLib = import("GLib")
if (GLib.getenv("WAYLAND_DISPLAY") != "wayland-test" || GLib.getenv("GDK_BACKEND") != "wayland" ||
    GLib.getenv("DISPLAY") != null) throw "Run sqgi tests/headless.nut"
local Gtk = import("Gtk","4.0")
local Adw = import("Adw","1")
local State = import("../src/state.nut")
local Gateway = import("../src/gateway.nut")
local Roster = import("../src/roster.nut")
local Config = import("../src/config.nut")
local Media = import("../src/media.nut")
local Theme = import("../src/theme.nut")
local Icon = import("../src/app_icon.nut")
local Rail = import("../src/ui/guild_rail.nut")
local Sidebar = import("../src/ui/channel_sidebar.nut")
local Chat = import("../src/ui/chat_view.nut")
local Members = import("../src/ui/member_list.nut")
local Dialogs = import("../src/ui/dialogs.nut")
local Layout = import("../src/ui/layout.nut")

Adw.init()
GLib.log_set_always_fatal(GLib.LogLevelFlags.level_critical | GLib.LogLevelFlags.level_warning)
local cfg = Config.default_config()
assert(cfg.layout == "official")
local legacy = Config.default_config()
legacy.layout = "pisschord"
assert(State.AppState(legacy).config.layout == "vdc")
local state = State.AppState(cfg)
local gateway = Gateway.DiscordGateway(state)
local requests = []
gateway.ws = {send_text=function(s) { requests.append(sqgi.json.parse(s)) }}
local media = Media.MediaCache()
local win = Gtk.Window.new()
Icon.register_icon(win)
win.set_default_size(1050,700)
Theme.apply_theme(cfg.theme)
state.me = {id="1", username="Test"}
state.upsert_guild({id="10",name="Home", owner_id="1", channels=[
    {id="11",name="general",type=0}, {id="12",name="voice",type=2}]})
state.upsert_guild({id="20",name="Second",owner_id="2",roles=[{id="20",permissions="1024"}],
    members=[{user=state.me,roles=[]}],channels=[
    {id="21",name="announcements",type=5},
    {id="22",name="private",type=0,permission_overwrites=[{id="20",type=0,deny="1024",allow="0"}]}]})
state.upsert_channel({id="30",type=1,recipients=[{id="31",username="Friend"}]})
for (local i=0;i<28;i++) state.upsert_guild({id=(100+i).tostring(),name="Server "+i,
    channels=[{id=(500+i).tostring(),name="chat",type=0}]})
foreach (cid in ["12","21","22","30","500","501"]) state.read_states[cid] <- {unread=true,mention_count=0}
state.read_states["21"].mention_count=2
state.guild_settings["100"] <- {muted=true}
local rows = Layout.unread(state)
assert(rows.len()==3 && rows[0].cid=="21" && rows[1].cid=="30" && rows[2].cid=="501")

local actions={
    lookup_author=Roster.author_lookup(gateway),
    send_typing=function() {},
    jump_to=function(gid,cid) { state.select_guild(gid); state.select_channel(cid) },
    select_guild_and_default_channel=function(gid) {
        state.select_guild(gid)
        state.select_channel(gid==null ? "30" : state.guild_channels[gid][0])
    }
}
local rail=Rail.GuildRail(state,media,actions)
local sidebar=Sidebar.ChannelSidebar(state,media,actions)
local chat=Chat.ChatView(state,media,actions,win)
local members=Members.MemberList(state,media,actions)
local layout=Layout.Layout(state,actions,rail,sidebar,chat,members)
win.set_child(layout.root)
actions.set_layout <- function(mode) { cfg.layout=mode; layout.apply(mode) }
local loop=GLib.MainLoop.new(null,false)
function wait(ms=150) {
    sqgi.timeout_add(ms,function(){loop.quit();return false})
    loop.run()
}
function find_author(widget) {
    if (widget.has_css_class("msg-author")) return widget
    for (local child=widget.get_first_child(); child!=null; child=child.get_next_sibling()) {
        local result=find_author(child)
        if (result!=null) return result
    }
    return null
}
state.mode="connected"
state.upsert_guild({id="10",roles=[{id="71",position=3,color=0x1256ab}]})
state.append_message({id="900",author={id="32",username="Writer"},channel_id="11",guild_id="10",content="Test message"})
actions.jump_to("10","11")
chat.set_composer_text("keep this draft")
chat.msg_box.get_last_child().add_css_class("kept")
rail.refresh()
win.present()
wait(300)
local author=find_author(chat.msg_box)
assert(author.get_label()=="Writer" && requests.len()==1 && requests[0].d.user_ids[0]=="32")
gateway._handle_dispatch("GUILD_MEMBERS_CHUNK",{guild_id="10",members=[
    {user={id="32",username="Writer"},nick="A & B",roles=["71"]}]})
assert(author.get_label().find("#1256ab")!=null && author.get_text()=="A & B")
local dialog=Dialogs.open_settings_dialog(win,state,actions)
wait()
local form=dialog.get_child().get_child().get_child()
local modes=form.get_first_child()
while (modes!=null && !modes.has_css_class("layout-options")) modes=modes.get_next_sibling()
assert(modes!=null && modes.get_first_child().get_active())
modes.get_last_child().set_active(true)
wait()
assert(cfg.layout=="vdc" && layout.modern && rail.horizontal)
assert(!state.show_members && cfg.show_members && !members.root.get_visible())
gateway._handle_dispatch("GUILD_ROLE_UPDATE",{guild_id="10",role={id="71",position=3,colors={primary_color=0xee1177}}})
assert(author.get_label().find("#ee1177")!=null && author.get_text()=="A & B")
gateway._handle_dispatch("GUILD_MEMBER_UPDATE",{guild_id="10",user={id="32"},roles=[]})
assert(!author.get_use_markup() && author.get_text()=="A & B")
assert(chat.msg_box.get_last_child().has_css_class("kept") && chat._get_composer_text()=="keep this draft")
assert(rail.root.get_height()<100 && layout.tabs.get_visible())
modes.get_first_child().set_active(true)
wait()
assert(!layout.modern && !rail.horizontal && !layout.tabs.get_visible() && state.show_members)
assert(chat.msg_box.get_last_child().has_css_class("kept") && chat._get_composer_text()=="keep this draft")
dialog.close()
actions.set_layout("vdc")
wait()
layout.buttons.people.emit("clicked")
wait()
assert(state.show_members && members.root.get_visible() && !sidebar.navigation.get_visible())
layout.buttons.inbox.emit("clicked")
assert(layout.inbox.get_visible() && !members.root.get_visible() && state.is_channel_unread("21"))
assert(layout.inbox_list.get_first_child().get_label()=="MENTIONS")
layout.inbox_list.get_first_child().get_next_sibling().emit("clicked")
wait(260)
assert(layout.page=="inbox" && state.selected_channel_id=="21" && !state.is_channel_unread("21"))
assert(layout.inbox_list.get_first_child().get_label()=="DIRECT MESSAGES")
layout.inbox_list.get_first_child().get_next_sibling().emit("clicked")
wait()
assert(state.selected_channel_id=="30" && !layout.buttons.people.get_visible())
layout.back.emit("clicked")
assert(state.selected_channel_id=="21" && layout.page=="channels")
layout.forward.emit("clicked")
assert(state.selected_channel_id=="30")
state.remove_channel("21")
gateway._handle_dispatch("GUILD_MEMBER_UPDATE",{guild_id="10",user={id="32"},roles=["71"]})
layout.move(-1)
assert(state.selected_channel_id=="11")
wait()
assert(find_author(chat.msg_box).get_label().find("#ee1177")!=null)
rail.item_widgets["127"].btn.emit("clicked")
wait()
assert(!layout.forward.get_sensitive() && state.selected_channel_id=="527")
assert(rail.scroll.get_hadjustment().get_value()>0)
foreach (i in [1,2,3]) {
    actions.set_layout("official")
    assert(state.show_members && members.root.get_visible())
    actions.set_layout("vdc")
}
Theme.apply_theme("adwaita-light")
for(local i=1;i<27;i++) state.read_states[(500+i).tostring()] <- {unread=true,mention_count=0}
layout.show_page("inbox")
wait()
assert(layout.inbox_limit==24)
local adj=layout.inbox.get_vadjustment()
adj.set_value(adj.get_upper())
wait()
assert(layout.inbox_limit>24)
state.reset_data()
assert(layout.history.len()==0 && !layout.back.get_sensitive() && layout.inbox_list.get_first_child()==null)
win.close()
print("Layout settings, draft retention, dock overflow, inbox, permissions and history passed\n")
