local State = import("../src/state.nut")
local Gateway = import("../src/gateway.nut")
local Roster = import("../src/roster.nut")
local state = State.AppState({})
local gateway = Gateway.DiscordGateway(state)
local sent = []
gateway.ws = {send_text=function(s) { sent.append(sqgi.json.parse(s)) }}
gateway._handle_dispatch("READY", {user={id="1"},guilds=[
    {id="10",name="First",members=[{user={id="1"}},{user={id="2"}}],
     channels=[{id="11",type=0},{id="12",type=0}]},
    {id="20",name="Second",channels=[{id="21",type=0}]}]})
state.select_guild("10")
state.select_channel("11")
Roster.subscribe(gateway)
Roster.subscribe(gateway)
assert(sent.len()==1 && sent.top().op==37)
function ranges() {return sent.top().d.subscriptions["10"].channels["11"]}
assert(ranges()[0][0]==0 && ranges()[0][1]==99)
function rows(index) {
    return {member={user={id=(5000+index).tostring(),username="Member"+index}, roles=[],
        presence={status=index<70?"online":"offline",activities=[]}}}
}
local all = [{group={id="online",count=70}}]
for (local i=0;i<230;i++) {
    if (i==70) all.append({group={id="offline",count=160}})
    all.append(rows(i))
}
function send(ops) {
    gateway._handle_dispatch("GUILD_MEMBER_LIST_UPDATE", {guild_id="10",id="everyone",member_count=230,
        groups=[{id="online",count=70},{id="offline",count=160}],ops=ops})
}
foreach (start in [0,100,200]) {
    if (start) Roster.subscribe(gateway,true)
    local n=sent.len()
    Roster.subscribe(gateway,true)
    assert(sent.len()==n && ranges().top()[0]==start)
    send([{op="SYNC",range=[start,start+99],items=all.slice(start,start==200?all.len():start+100)}])
    assert(state.roster.synced && state.roster.next_page==start+100)
}
assert(state.roster.slots.len()==232 && state.roster.slots.top()=="5229")
assert(state.presences["5000"].status=="online" && state.presences["5229"].status=="offline")
Roster.subscribe(gateway,true)
assert(sent.len()==3)
send([{op="UPDATE",index=1,item=rows(231)}, {op="DELETE",index=2},{op="INSERT",index=2,item=rows(232)}])
assert(state.roster.slots[1]=="5231" && state.roster.slots[2]=="5232")
state.select_channel("12")
Roster.subscribe(gateway)
assert("12" in sent.top().d.subscriptions["10"].channels && !state.roster.synced)
state.select_guild("20")
state.select_channel("21")
Roster.subscribe(gateway)
assert(!sent.top().d.subscriptions["10"].channels.len() && "21" in sent.top().d.subscriptions["20"].channels)
send([{op="SYNC",range=[0,99],items=[rows(300)]}])
assert(!state.roster.synced && !("5300" in state.users))
// Summary counts and inline counts are independent. Unknown counts must
// preserve both the header and the final member, including on partial updates.
function partial(groups, ops) {
    gateway._handle_dispatch("GUILD_MEMBER_LIST_UPDATE", {guild_id="20",id="everyone",
        member_count=2, groups=groups, ops=ops})
}
partial([{id="online"}, {id="offline",count=null}], [{op="SYNC",range=[0,99],
    items=[{group={id="online"}},rows(301),{group={id="offline",count=1}},rows(302)]}])
local view = state.roster
assert(view.slots.len()==4 && view.total==4 && view.slots.top()=="5302")
assert(view.slots[0].count==null && view.slots[2].count==1)
partial([{id="online",count=0},{id="offline",count=2}],[])
assert(view.group_counts.online==0 && view.group_counts.offline==2)
partial(null,[{op="UPDATE",index=0,item={group={id="online"}}}])
assert(view.slots.len()==4 && view.group_counts.online==0)
state.show_members=false
Roster.subscribe(gateway)
assert(state.roster==null && !sent.top().d.subscriptions["20"].channels.len())
state.show_members=true
gateway.auth_type="bot"
Roster.subscribe(gateway)
assert(sent.top().op==8 && sent.top().d.limit==0)
print("Channel member pages, presence, updates, stale events and unsubscribe passed\n")

// History may omit guild_id, include partial membership or predate a role change.
state.show_members=false
gateway.auth_type="user"
state.upsert_guild({id="20",roles=[
    {id="100",position=1,color=0x123456},
    {id="200",position=4,colors={primary_color=0x004422}},
    {id="300",position=5,colors={primary_color=0}}]})
local history={id="9900",channel_id="21",author={id="90",username="Writer"},
    member={roles=["300","200","100"]}}
state.set_channel_messages("21",[history])
assert(state.get_role_color_hex("90","20")=="#004422")
gateway._handle_dispatch("GUILD_MEMBER_UPDATE",{guild_id="20",user={id="90"},roles=["100"]})
state.set_channel_messages("21",[history])
assert(state.get_role_color_hex("90","20")=="#123456")
assert(state.get_role_color_hex("90","10")==null && state.get_role_color_hex("90",null)==null)
local lookup=Roster.author_lookup(gateway)
local GLib=import("GLib")
local loop=GLib.MainLoop.new(null,false)
function flush() {
    sqgi.timeout_add(260,function(){loop.quit();return false})
    loop.run()
}
local before=sent.len()
foreach (uid in ["90","91","91","92","93"]) lookup("20","21",uid)
state.upsert_member("20",{user_id="92",roles=[]})
flush()
assert(sent.len()==before+1 && sent.top().op==8 && sent.top().d.guild_id=="20")
local ids=sent.top().d.user_ids
ids.sort()
assert(ids.join(",")=="91,93")
lookup("20","21","91")
flush()
assert(sent.len()==before+1)
lookup("20","21","94")
state.select_guild("10")
state.select_channel("11")
flush()
assert(sent.len()==before+1)
print("History role colours and batched author requests with hidden roster passed\n")
