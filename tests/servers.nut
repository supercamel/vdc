// Offline gateway and REST fixtures for actions on a background server.
local GLib = import("GLib")
local State = import("../src/state.nut")
local Gateway = import("../src/gateway.nut")
local Settings = import("../src/server_settings.nut")
local Servers = import("../src/server_actions.nut")
local state = State.AppState({})
local gateway = Gateway.DiscordGateway(state)
local me = {id="10",username="User"}
gateway._handle_dispatch("READY", {user=me, guilds=[
    {id="1",name="Reading",owner_id="10",channels=[{id="11",type=0}]},
    {id="2",name="Background",owner_id="30",members=[{user=me,roles=[]}],
     roles=[{id="2",permissions="67109889",position=0}],
     channels=[{id="20",type=4},{id="21",type=0,parent_id="20",last_message_id="100"},
               {id="22",type=0,last_message_id="200"}]}
], user_guild_settings={entries=[{guild_id="2", flags=8193, message_notifications=1, muted=true,
    channel_overrides=[{channel_id="20",muted=true},{channel_id="22",flags=4096,message_notifications=0}]}]}})
state.select_guild("1")
state.select_channel("11")
local s = state.guild_settings["2"]
assert(Settings.muted(s) && Settings.show_all(s))
assert(!Settings.should_notify(state, "2", "22", true))
assert(Settings.muted(Settings.mute_patch(900)) && Settings.muted(Settings.mute_patch(-1)))
assert(!Settings.muted({muted=true, mute_config={end_time="2020-05-04T00:00:00Z"}}))
gateway._handle_dispatch("USER_GUILD_SETTINGS_UPDATE", {guild_id="2",muted=false,hide_muted_channels=true})
assert(!Settings.muted(s) && Settings.should_notify(state, "2", "22", false))
assert(!Settings.should_notify(state, "2", "21", true))
assert(!Settings.visible(state,"2",state.channels["21"]))
assert(state.get_viewable_text_channels("2").len()==1)
assert(Settings.toggle_all(s).flags==16385)
state.read_states["11"] <- {unread=true,mention_count=0}
state.read_states["21"] <- {unread=true,mention_count=2}
local reads = Servers.mark_read(state, "2")
assert(reads.len()==1 && reads[0].channel_id=="21" && reads[0].message_id=="100")
assert(state.is_channel_unread("11") && !state.is_channel_unread("21"))
local prefs = {restricted_guilds=["1"],guild_folders=[
    {id=100,name="Work",color=42,guild_ids=["1"]},{id=null,guild_ids=["2"]}]}
local requests = [], fail_delete = false
local rest = {
    request=async function(method, path, body=null) {
        requests.append({method=method,path=path,body=body})
        if (path=="/guilds/1" && fail_delete) throw "Delete failed"
        if (path=="/users/@me/settings" && method=="GET") return prefs
        if (path=="/channels/21/invites") return {code="test"}
        if (path=="/users/10/profile?guild_id=2") return {guild_member_profile={pronouns="they"}}
    }
}
async function check() {
    await Servers.run(state,rest,"2","settings",Settings.toggle_all(s))
    assert(requests.top().path=="/users/@me/guilds/2/settings" && requests.top().body.len()==1)
    assert(!Settings.show_all(s) && Settings.toggle_all(s).flags==8193)
    assert(Settings.visible(state,"2",state.channels["22"]))
    await Servers.run(state,rest,"2","settings",{hide_muted_channels=false})
    assert(!Settings.visible(state,"2",state.channels["21"]))
    assert((await Servers.run(state,rest,"2","invite"))=="https://discord.gg/test")
    assert(requests.top().body.max_uses==1)
    assert(await Servers.run(state,rest,"2","privacy"))
    await Servers.run(state,rest,"2","privacy",false)
    assert(requests.top().body.restricted_guilds.join(",")=="1,2")
    assert(prefs.restricted_guilds.len()==1)
    local data = await Servers.run(state,rest,"2","profile")
    assert(data.can_nick && data.pronouns=="they")
    await Servers.run(state,rest,"2","profile",{nick="Nickname"})
    assert(state.get_display_name("10","2")=="Nickname")
    await Servers.run(state,rest,"2","move","100")
    local folders = requests.top().body.guild_folders
    assert(folders.len()==1 && folders[0].color==42 && folders[0].guild_ids.join(",")=="1,2")
    assert(prefs.guild_folders[0].guild_ids.len()==1)
    await Servers.run(state,rest,"2","move","top")
    assert(state.guild_order[0]=="2")
    local denied = false
    try { await Servers.run(state,rest,"1","leave") } catch(e) { denied=true }
    assert(denied && "1" in state.guilds)
    local before = requests.len()
    state.roles["2"]["2"].permissions = "8"
    assert(state.can_manage_guild("2") && !state.owns_guild("2"))
    foreach (test in [["2","Background"], ["1","Wrong name"]]) {
        denied = false
        local gid = test[0]
        try { await Servers.run(state,rest,gid,"delete",{guild=state.guilds[gid],name=test[1]}) }
        catch(e) { denied=true }
        assert(denied && requests.len()==before && gid in state.guilds)
    }
    await Servers.run(state,rest,"2","leave")
    assert(requests.top().method=="DELETE" && requests.top().path=="/users/@me/guilds/2")
    assert(!("2" in state.guilds) && !("21" in state.channels))
    assert(state.selected_guild_id=="1" && state.selected_channel_id=="11")
    local target = {guild=state.guilds["1"],name="Reading"}
    denied = false
    try { await Servers.run(state,rest,"1","delete",{guild=clone target.guild,name=target.name}) }
    catch(e) { denied=true }
    assert(denied && requests.top().path=="/users/@me/guilds/2")
    fail_delete = true
    denied = false
    try { await Servers.run(state,rest,"1","delete",target) } catch(e) { denied=true }
    assert(denied && requests.top().path=="/guilds/1" && "1" in state.guilds && "11" in state.channels)
    fail_delete = false
    await Servers.run(state,rest,"1","delete",target)
    assert(requests.top().method=="DELETE" && requests.top().path=="/guilds/1")
    assert(!("1" in state.guilds) && !("11" in state.channels))
}
local loop = GLib.MainLoop.new(null,false), failure=null
check().then(function(_) {loop.quit()}).catch(function(e) {failure=e;loop.quit()})
loop.run()
if (failure!=null) throw failure
print("Server preferences, invites, profile, read state, move, leave and owner deletion passed\n")
