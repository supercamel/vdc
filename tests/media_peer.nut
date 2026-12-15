// Local gateway fixture. Never opens a physical device or an external socket.
local GLib=import("GLib")
local Media=import("Vdc","1.0")
local Call=import("../src/workers/call.nut")
assert(GLib.getenv("VDC_TEST_TONE")=="1" && Media.init())
local uid=GLib.getenv("PEER")
local loop=GLib.MainLoop.new(null,false)
local frames=0,levels=0
local peer=Call({user_id=uid,server_id="42",channel_id="123",stream=false,session_id="fixture",token="fixture"},function(msg) {
    if("error" in msg || "failed" in msg || "warning" in msg) {
        print(sqgi.json.stringify(msg)+"\n")
        loop.quit()
    }
    if("frame" in msg && msg.frame.find("/9j/")==0) frames++
    if("mic" in msg && msg.mic.peak > -80) levels++
})
peer.target=uid=="10"?"20":"10"
peer.view=1
peer.controls({muted=false,deaf=false,input_device="",input_gain=100,camera="test"})
peer.open_socket("ws://127.0.0.1:"+GLib.getenv("PORT")+"/"+uid)
local start=GLib.get_monotonic_time()
sqgi.timeout_add(6,function() {
    local now=GLib.get_monotonic_time()
    peer.tick(now)
    if(now-start>4000000) {
        print(Media.stats(peer.media)+" frames="+frames+" levels="+levels+"\n")
        loop.quit()
        return false
    }
    return true
})
loop.run()
peer.close()
