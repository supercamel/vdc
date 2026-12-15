// Offline Discord gateway and REST fixtures.
local GLib = import("GLib")
local State = import("../src/state.nut")
local Gateway = import("../src/gateway.nut")
local Emoji = import("../src/emoji.nut")
local Admin = import("../src/guild_admin.nut")
local state = State.AppState({})
local gateway = Gateway.DiscordGateway(state)
local me = {id = "10", username = "test"}
local everyone = {id = "100", permissions = "1024"}
local admin = {id = "200", permissions = "1125899906842632"}
local channel = {guild_id = "100", permission_overwrites = [{id = "10", deny = "1040"}]}
gateway._handle_dispatch("READY", {
    user = me,
    guilds = [
        {id = "100", properties = {name = "Test", owner_id = "20"}, roles = [everyone, admin]},
        {id = "101", owner = true}, {id = "102", owner_id = "10"},
        {id = "103", permissions = "32"}, {id = "104", permissions = "16"},
        {id = "105", roles = [admin], members = [{user_id = "10", roles = ["200"]}]}
    ],
    merged_members = [[{user_id = "10", roles = ["200"]}]]
})
assert(state.can_manage_guild("100") && state.can_manage_channels("100", channel))
assert(state.can_view_channel(channel))
assert(state.can_manage_guild("101") && state.can_manage_guild("102"))
assert(state.can_manage_guild("103") && !state.can_manage_channels("103"))
assert(!state.can_manage_guild("104") && state.can_manage_channels("104"))
assert(state.can_manage_guild("105") && !state.can_manage_guild("missing"))
assert(!state.can_manage_guild(null) && !state.can_manage_channels(null))

state.select_guild("100")
gateway._handle_dispatch("GUILD_EMOJIS_UPDATE", {guild_id="100", emojis=[
    {id="1", name="PiCheers", animated=true, roles=["200"]},
    {id="2", name="PiWave", roles=[]},
    {id="3", name="PiHidden", roles=["201"]},
    {id="4", name="PiGone", available=false}
]})
assert(Emoji.search("picheers", state)[0].insert_text == "<a:PiCheers:1>")
assert(Emoji.search("PIWAVE", state)[0].insert_text == "<:PiWave:2>")
assert(Emoji.search("pihidden", state).len() == 0)
assert(Emoji.search("pigone", state).len() == 0)
local MD = import("../src/markdown.nut")
state.guilds["100"].emojis.append({id="654", name="PES_Hypers"})
assert(Emoji.expand(":pes_hypers: :PiCheers:", state, "100") == "<:PES_Hypers:654> <a:PiCheers:1>")
foreach (text in ["`:PES_Hypers:`", "\\:PES_Hypers:", "<:PES_Hypers:654>", ":PiHidden:", ":PiGone:", ":unknown:"])
    assert(Emoji.expand(text, state, "100") == text)
local icons = []
local rich = MD.discord_to_pango("🐱 **:PES_Hypers:** <a:External:777> `<:code:99>` <:bad:abc>", state, "100", icons)
assert(icons.len()==2 && icons[0].id=="654" && icons[1].animated && icons[1].id=="777")
assert(rich.find("<b><emoji/></b>") != null && rich.find("&lt;:code:99&gt;") != null)
state.select_guild(null)
assert(Emoji.search("picheers", state).len() == 0)
assert(Emoji.search("heart", state)[0].insert_text == "❤️")
assert(Emoji.search("+1", state)[0].insert_text == "👍")

local changes = 0
state.bus.on("permissions_updated", function(gid) { changes++ })
gateway._handle_dispatch("GUILD_ROLE_UPDATE", {guild_id = "100", role = {id = "200", permissions = "32"}})
assert(state.can_manage_guild("100") && !state.can_manage_channels("100"))
assert(!state.can_view_channel(channel))
gateway._handle_dispatch("GUILD_MEMBER_UPDATE", {guild_id = "100", user = me, roles = []})
assert(!state.can_manage_guild("100"))
gateway._handle_dispatch("GUILD_MEMBERS_CHUNK", {guild_id = "100", members = [{user = me, roles = ["200"]}]})
assert(state.can_manage_guild("100"))
gateway._handle_dispatch("GUILD_ROLE_DELETE", {guild_id = "100", role_id = "200"})
assert(!state.can_manage_guild("100") && changes == 4)
gateway._handle_dispatch("GUILD_ROLE_CREATE", {guild_id = "100", role = {id = "200", permissions = "16"}})
assert(!state.can_manage_guild("100") && state.can_manage_channels("100"))
local overrides = [{id = "100", deny = "1040"}, {id = "200", allow = "1040"}]
local ch = {guild_id = "100", permission_overwrites = overrides}
assert(state.can_manage_channels("100", ch) && state.can_view_channel(ch))
overrides.append({id = "10", deny = "1040"})
assert(!state.can_manage_channels("100", ch) && !state.can_view_channel(ch))

local calls = []
local rest = {
    get_guild_member = async function(gid, uid) {
        assert(gid == "100" && uid == "10")
        calls.append("member")
        await sqgi.sleep(1)
        return {roles = ["200"]}
    },
    get_guild_roles = async function(gid) {
        calls.append("roles")
        return [everyone, admin]
    },
    edit_guild = async function(gid, patch) {
        calls.append("edit")
        if ("icon" in patch) return {id=gid,icon=patch.icon==null ? null : "uploaded-hash"}
        return {id = gid, name = patch.name}
    }
}

async function check_requests() {
    state.reset_data()
    state.upsert_guild({id = "100", members = [{user_id = "20", roles = []}, {user_id = "30", roles = []}]})
    await Admin.load_permissions(state, rest, "100")
    await Admin.load_permissions(state, rest, "100")
    assert(calls.len() == 2 && state.can_manage_guild("100"))
    await Admin.save(state, rest, "100", {name = "New name"})
    assert(state.guilds["100"].name == "New name" && calls.len() == 3)
    await Admin.save(state, rest, "100", {icon="data:image/png;base64,fixture"})
    assert(state.guilds["100"].icon=="uploaded-hash")
    await Admin.save(state, rest, "100", {icon=null})
    assert(state.guilds["100"].icon==null && state.guilds["100"].name=="New name")
    local overwrites = [{type = 0, id = "100", deny = "1024", allow = "0"}]
    state.upsert_channel({id = "300", type = 4, guild_id = "100", name = "Games", permission_overwrites = overwrites})
    state.upsert_channel({id = "301", type = 4, guild_id = "100", name = "Lobby", permission_overwrites = []})
    state.upsert_channel({id = "302", type = 4, guild_id = "999", name = "Other server"})
    local requests = []
    rest.create_channel <- async function(gid, payload) {
        requests.append(payload)
        local result = clone payload
        result["id"] <- (400 + requests.len()).tostring()
        return result
    }
    rest.edit_channel <- async function(cid, patch) {
        requests.append(patch)
        local result = clone patch
        result["id"] <- cid
        return result
    }
    local placed = []
    state.bus.on("channel_placed", function(id) { placed.append(id) })
    foreach (kind in [0, 2]) {
        local fields = {name = "test", type = kind, parent_id = "300"}
        local created = await Admin.save_channel(state, rest, "100", null, fields)
        assert(created.guild_id == "100" && created.parent_id == "300" && created.type == kind)
        assert(placed.top() == "300")
        await Admin.save_channel(state, rest, "100", created.id, {parent_id = "301"})
        assert(requests.top().len() == 1 && created.parent_id == "301" && placed.top() == "301")
        await Admin.save_channel(state, rest, "100", created.id, {parent_id = "300"}, true)
        assert(requests.top().permission_overwrites == overwrites && placed.top() == "300")
        await Admin.save_channel(state, rest, "100", created.id, {parent_id = null})
        assert(sqgi.json.stringify(requests.top()) == "{\"parent_id\":null}" && created.parent_id == null)
    }
    assert(requests.len() == 8 && placed.len() == 6)
    assert(!state.can_place_channel("100", "302") && !state.can_place_channel("100", "401"))
    assert(!state.can_categorize({type = 4}) && !state.can_categorize({type = 11}))
    state.upsert_guild({id = "100", roles = [everyone, {id = "200", permissions = "16"}]})
    assert(!state.can_edit_channel("401")) // Synced overrides survive a normal move.
    state.upsert_channel({id = "401", guild_id = "100", permission_overwrites = []})
    assert(state.can_edit_channel("401") && !state.can_place_channel("100", "300"))
    assert(!state.can_sync_category(state.channels["401"], "301"))
    foreach (dest in ["300", "302", "401", "deleted"]) {
        local denied = false
        try {
            await Admin.save_channel(state, rest, "100", "401", {parent_id = dest})
        } catch (e) { denied = true }
        assert(denied && requests.len() == 8)
    }
    gateway._handle_dispatch("GUILD_MEMBER_UPDATE", {guild_id = "100", user = me, roles = []})
    local rejected = false
    try {
        await Admin.save(state, rest, "100", {icon = "Denied"})
    } catch (e) { rejected = true }
    assert(rejected && calls.len() == 5)

    // An in-flight lookup must not update a replacement guild after a reset.
    rest.get_guild_member = async function(gid, uid) {
        state.reset_data()
        state.upsert_guild({id = gid})
        return {roles = ["200"]}
    }
    state.reset_data()
    state.upsert_guild({id = "100"})
    await Admin.load_permissions(state, rest, "100")
    assert(state.my_role_ids("100") == null && !state.can_manage_guild("100"))
}

local loop = GLib.MainLoop.new(null, false)
local failure = null
check_requests().then(function(_) { loop.quit() }).catch(function(e) {
    failure = e
    loop.quit()
})
loop.run()
if (failure != null) throw failure
print("Permission and server update tests passed\n")
