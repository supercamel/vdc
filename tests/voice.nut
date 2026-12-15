// No real gateway or devices. Exercise the two independent join events.
local State = import("../src/state.nut")
local Voice = import("../src/voice.nut")
local Gateway = import("../src/gateway.nut")
local state = State.AppState({})
state.me = {id="10"}
local events = Gateway.DiscordGateway(state)
events._handle_dispatch("READY_SUPPLEMENTAL", {guilds=[{id="20", voice_states=[
    {channel_id="30", user_id="11", self_stream=true, self_video=true}
]}]})
assert(state.voice_media["20"]["11"].screen && state.voice_media["20"]["11"].camera)
events._handle_dispatch("VOICE_STATE_UPDATE", {guild_id="20", channel_id="32", user_id="11", self_video=true})
assert(!state.voice_media["20"]["11"].screen && !state.voice_states["20"]["30"].len())
events._handle_dispatch("PASSIVE_UPDATE_V2", {guild_id="20", removed_voice_states=["11"]})
assert(!("11" in state.voice_media["20"]))
local commands = []
local created = 0, deleted = 0, resumed = 0
local gateway = {
    send_stream_watch = function(key) { assert(key == "guild:20:30:11"); return true },
    send_stream_create = function(gid,cid) { created++; return true },
    send_stream_delete = function(key) { deleted++ },
    send_stream_set_paused = function(key, paused) { if (!paused) resumed++ },
    send_voice_state = function(gid, cid, mute, deaf, cam) { commands.append([gid, cid, mute, deaf, cam]); return true }
}
local connections = []
local factory = function(cb) {
    local c = {
        ready = false, closed = false, options = null, settings = null,
        connect = function(opts) { options = opts },
        send = function(opts) { settings = opts },
        event = function(msg) { if ("ready" in msg) ready = true; cb(msg) },
        close = function() { closed = true }
    }
    connections.append(c)
    return c
}
local voice = Voice.VoiceManager(state, gateway, factory)
local server = {guild_id="20", token="fixture", endpoint="example.invalid"}
local update = {guild_id="20", user_id="10", channel_id="30", session_id="one"}
voice.join_channel("20", "30", "Music")
state.bus.emit("voice_server_update", server)
state.bus.emit("voice_state_update", {guild_id="40", user_id="10", channel_id="30", session_id="other"})
assert(connections.len() == 0 && !voice.is_connected())
state.bus.emit("voice_state_update", update)
assert(connections.len() == 1 && connections[0].options.session_id == "one")
local c = connections[0]
c.event({ready=true})
c.event({encrypted=true})
assert(voice.is_connected() && voice.encrypted && !c.settings.muted)
local updates = commands.len()
voice.set_ptt(true, "F8")
assert(c.settings.muted && !voice.muted && voice.input_status()=="Hold F8 to talk")
voice.hold_ptt(1,true)
assert(!c.settings.muted && voice.ptt_held)
voice.hold_ptt(2,true)
voice.hold_ptt(1,false)
assert(!c.settings.muted)
voice.hold_ptt(2,false)
assert(c.settings.muted && commands.len()==updates)
voice.hold_ptt(1,true)
voice.toggle_mute()
voice.hold_ptt(1,true)
assert(!voice.ptt_held && c.settings.muted)
voice.toggle_mute()
assert(c.settings.muted && !voice.muted)
voice.toggle_deafen()
voice.hold_ptt(1,true)
voice.toggle_deafen()
assert(!voice.ptt_held && c.settings.muted && !c.settings.deaf)
voice.hold_ptt(1,true)
c.event({encrypted=false})
assert(c.settings.muted && !voice.ptt_held)
c.event({encrypted=true})
assert(c.settings.muted)
voice.set_ptt(false, "F8")
assert(!c.settings.muted)
voice.set_input("fixture", 175)
assert(c.settings.input_device=="fixture" && c.settings.input_gain==175)
local sample={source="Fixture",peak=-14,rms=-20,rate=50,sent=130}
c.event({mic=sample})
assert(voice.mic==sample && voice.input_status()=="50 packets/s sent")
local blocked = clone update
blocked.mute <- true
state.bus.emit("voice_state_update", blocked)
assert(voice.input_status()=="Server muted")
state.bus.emit("voice_state_update", update)
voice.toggle_mute()
c.event({mic=sample})
assert(voice.mic==null && voice.input_status()=="Microphone muted")
voice.toggle_mute()
assert(c.settings.input_device=="fixture" && c.settings.input_gain==175)
voice.toggle_screen_share()
assert(c.settings.desktop == "select" && !created)
local old_share = c.settings.share
voice.toggle_screen_share()
assert(!voice.screen_on && !deleted && c.settings.desktop == "stop")
foreach (first in [true,false]) {
    voice.toggle_screen_share()
    c.event({share=old_share, selected=true})
    assert(voice.stream_key == null)
    c.event({share=voice.share_id, selected=true})
    local allocation = {stream_key="guild:20:30:10", rtc_server_id="999", paused=true}
    local target = {stream_key=allocation.stream_key, endpoint="stream.invalid", token="fixture"}
    if (first) state.bus.emit("stream_create", allocation)
    else state.bus.emit("stream_server_update", target)
    assert(!voice.stream_started)
    if (first) state.bus.emit("stream_server_update", target)
    else state.bus.emit("stream_create", allocation)
    assert(c.settings.desktop == "start" && c.settings.server_id == "999" && voice.stream_started)
    c.event({share=voice.share_id, live=true})
    assert(voice.status_text == "Live · Desktop")
    voice.toggle_screen_share()
    assert(!voice.screen_on && voice.is_connected() && c.settings.desktop == "stop")
}
assert(created == 2 && deleted == 2 && resumed == 2)
c.event({camera_user="11", available=true})
assert(state.voice_media["20"]["11"].camera)
voice.watch("11", false)
assert(c.settings.watch == "camera" && c.settings.target == "11")
local camera_view = c.settings.view
voice.watch("11", true)
local remote_key = "guild:20:30:11"
state.bus.emit("stream_server_update", {stream_key=remote_key, endpoint="watch.invalid", token="fixture"})
state.bus.emit("stream_create", {stream_key=remote_key, rtc_server_id="500"})
assert(c.settings.watch == "screen" && c.settings.server_id == "500" && c.settings.view != camera_view)
c.event({view=camera_view, error="stale"})
assert(voice.viewing != null && !voice.screen_on && voice.is_connected())
state.bus.emit("stream_delete", {stream_key=remote_key})
assert(voice.viewing == null && c.settings.watch == "stop" && voice.is_connected())
voice.watch("11", true)
voice.stop_viewing()
assert(deleted == 3 && voice.view_timer == 0)
voice.toggle_webcam("/dev/video0")
assert(c.settings.camera == "/dev/video0" && commands.top()[4])
c.event({failed="camera"})
assert(!voice.camera_on && !commands.top()[4] && voice.is_connected())
voice.toggle_deafen()
assert(c.settings.deaf && c.settings.muted)
voice.toggle_deafen()
assert(!c.settings.deaf && !c.settings.muted && !commands.top()[2])
voice.toggle_mute()
voice.toggle_deafen()
voice.toggle_deafen()
assert(!c.settings.deaf && c.settings.muted && commands.top()[2])
voice.toggle_deafen()
voice.toggle_mute()
assert(!c.settings.deaf && !c.settings.muted)
voice.join_channel("20", "31", "Lounge")
assert(c.closed && voice.voice_session_id == null)
state.bus.emit("voice_state_update", {guild_id="20", user_id="10", channel_id=null})
state.bus.emit("voice_state_update", update)
assert(connections.len() == 1)
update.channel_id = "31"
update.session_id = "two"
state.bus.emit("voice_state_update", update)
state.bus.emit("voice_server_update", server)
assert(connections.len() == 2 && connections[1].options.session_id == "two")
connections[1].event({error="Voice UDP discovery timed out"})
assert(voice.failed && !voice.is_connected() && commands.top()[1] == null)
voice.leave_channel()
assert(!voice.failed && voice.join_timer == 0)
print("Voice state and media controls passed\n")

local rings = []
voice.join_channel(null, "77", "Other", function(cid) { rings.append(cid) })
assert(commands.top()[0] == null && commands.top()[1] == "77")
events._handle_dispatch("VOICE_SERVER_UPDATE", {guild_id=null,channel_id="78",endpoint="other",token="fixture"})
events._handle_dispatch("VOICE_STATE_UPDATE", {user_id="10",channel_id="77",session_id="dm"})
assert(connections.len() == 2)
events._handle_dispatch("VOICE_SERVER_UPDATE", {guild_id=null,channel_id="77",endpoint="dm.invalid",token="fixture"})
local call = connections.top()
assert(call.options.server_id == "77" && call.options.session_id == "dm" && !rings.len())
call.event({ready=true})
assert(rings.len()==1 && rings[0]=="77")
voice.toggle_mute()
assert(commands.top()[0]==null && commands.top()[1]=="77" && commands.top()[2])
voice.leave_channel()
assert(call.closed && commands.top()[0]==null && commands.top()[1]==null)
voice.join_channel(null, "78", "Second call", function(cid) { rings.append(cid) })
events._handle_dispatch("VOICE_SERVER_UPDATE", {channel_id="78",endpoint="dm.invalid",token="fixture"})
events._handle_dispatch("CALL_CREATE", {channel_id="78",voice_states=[
    {user_id="10",channel_id="78",session_id="next-dm"}
]})
assert(connections.top().options.session_id == "next-dm")
events._handle_dispatch("CALL_DELETE", {channel_id="78"})
assert(connections.top().closed && voice.channel_id==null && rings.len()==1)
print("Private voice join, ring, mute and disconnect passed\n")
