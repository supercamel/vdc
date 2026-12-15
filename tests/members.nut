// Local fixtures only. Exercise the same member operations used by the GTK menu.
local GLib = import("GLib")
local State = import("../src/state.nut")
local Gateway = import("../src/gateway.nut")
local Members = import("../src/member_actions.nut")
local state = State.AppState({})
state.me = {id="10", username="me"}
local gateway = Gateway.DiscordGateway(state)
local me = {user=state.me, roles=["11"]}
local other = {user={id="20", username="other"}, roles=["21"]}
state.upsert_guild({id="1", name="First", owner_id="30", members=[
    me,other,{user={id="30"}, roles=[]},{user={id="40"}, roles=["11"]}],
    roles=[{id="1",name="@everyone",position=0,permissions="67108864"},
           {id="11",name="Admin",position=5,permissions="8"},
           {id="21",name="Lower",position=2,permissions="0"},
           {id="22",name="Other",position=1,permissions="0"},
           {id="23",name="Bot",position=1,managed=true,permissions="0"}]})
state.upsert_guild({id="2",name="Second",owner_id="10",channels=[{id="55",type=0,name="chat"}]})
local p = Members.permissions(state, "1", "20")
assert(p.nick && p.roles && p.timeout && p.kick && p.ban)
assert(!Members.permissions(state, "1", "30").ban)
assert(!Members.permissions(state, "1", "40").kick)
assert(!Members.permissions(state, "1", "10").ban)
assert(!Members.editable_role(p, "1", state.roles["1"]["23"]))
assert(!Members.editable_role(p, "1", state.roles["1"]["11"]))
assert(Members.editable_role(p, "1", state.roles["1"]["21"]))
assert(Members.invite_channel(state, "1", "20") == null)
assert(Members.invite_channel(state, "2", "20") == "55")
local requests = []
local rest = {
    request = async function(method, path, body=null) {
        requests.append({method=method,path=path,body=body})
        if (path == "/channels/55/invites") return {code="fixture"}
    },
    create_dm = async function(uid) {
        assert(uid=="20")
        return {id="77",type=1,recipients=[other.user]}
    },
    send_message = async function(cid, content) {
        assert(cid=="77" && content=="https://discord.gg/fixture")
        requests.append({method="DM"})
    }
}
async function check() {
    await Members.manage(state,rest,"1","20","nick","  New Name ")
    assert(requests.top().path=="/guilds/1/members/20" && state.get_display_name("20","1")=="New Name")
    await Members.manage(state,rest,"1","20","nick"," ")
    assert(requests.top().body.nick==null && state.get_display_name("20","1")=="other")
    await Members.manage(state,rest,"1","20","grant","22")
    assert(requests.top().method=="PUT" && state.members["1"]["20"].roles.len()==2)
    await Members.manage(state,rest,"1","20","revoke","22")
    assert(requests.top().method=="DELETE" && state.members["1"]["20"].roles.len()==1)
    await Members.manage(state,rest,"1","20","timeout",true)
    assert(requests.top().body.communication_disabled_until!=null)
    await Members.manage(state,rest,"1","20","timeout",false)
    assert(requests.top().body.communication_disabled_until==null)
    state.upsert_member("1",{user_id="10", roles=[]})
    local denied=false, before=requests.len()
    try { await Members.manage(state,rest,"1","20","kick") } catch(e) { denied=true }
    assert(denied && requests.len()==before && !Members.permissions(state,"1","20").nick)
    await Members.manage(state,rest,"1","10","nick","Me")
    assert(requests.top().path=="/guilds/1/members/@me")
    state.upsert_member("1",me)
    await Members.relationship(state,rest,"20","friend")
    assert(requests.top().path=="/users/@me/relationships/20" && state.relationships["20"].type==4)
    gateway._handle_dispatch("RELATIONSHIP_ADD",{id="20",type=1})
    await Members.relationship(state,rest,"20","ignore")
    assert(state.hidden_author("20") && state.relationships["20"].type==1)
    assert(requests.top().path=="/users/@me/relationships/20/ignore")
    await Members.relationship(state,rest,"20","unignore")
    assert(!state.hidden_author("20") && state.relationships["20"].type==1)
    await Members.relationship(state,rest,"20","block")
    assert(requests.top().body.type==2 && state.hidden_author("20"))
    await Members.relationship(state,rest,"20","unblock")
    assert(!state.hidden_author("20"))
    gateway._handle_dispatch("RELATIONSHIP_REMOVE",{id="20"})
    assert(!("20" in state.relationships))
    state.upsert_channel({id="66", type=3, recipients=[other.user]})
    await Members.invite(state,rest,"2","20")
    assert(requests.top().method=="DM" && requests[requests.len()-2].body.max_uses==1)
    assert((await Members.direct_channel(state,rest,"20"))=="77")
    await Members.manage(state,rest,"1","20","kick")
    assert(requests.top().method=="DELETE" && !("20" in state.members["1"]))
    state.upsert_member("1", other)
    await Members.manage(state,rest,"1","20","ban")
    assert(requests.top().path=="/guilds/1/bans/20" && requests.top().body.delete_message_seconds==0)
}
local loop = GLib.MainLoop.new(null, false), failure=null
check().then(function(_) { loop.quit() }).catch(function(e) { failure=e; loop.quit() })
loop.run()
if (failure!=null) throw failure
print("Member management, relationships, nicknames and invites passed\n")
