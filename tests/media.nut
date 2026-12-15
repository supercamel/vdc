// Exercise the runtime and codec plugins shipped with the installer.
local M=import("Vdc","1.0")
local GLib=import("GLib")
local Gst=import("Gst","1.0")
assert(GLib.getenv("VDC_TEST_TONE")=="1" && M.init())
local plugins=["opusenc","opusdec","vp8enc","vp8dec","rtpjitterbuffer","rtpopusdepay",
               "rtpvp8depay","rtph264depay","jpegenc","jpegdec","level","decodebin"]
if(import("system").os.name=="windows")
    plugins.extend(["wasapi2src","wasapi2sink","ksvideosrc","d3d11screencapturesrc","d3d11download"])
else plugins.extend(["pulsesrc","pulsesink","v4l2src","ximagesrc","pipewiresrc"])
foreach(name in plugins) {
    if(Gst.ElementFactory.find(name)==null) throw "Missing GStreamer element "+name
}
assert(M.h264())
local c=M.create()
assert(M.start(c,"456","123",1).get_size()>100)
M.audio(c,true,false,"",100,true)
M.camera(c,"test")
local frames=0,meters=0
for(local i=0;i<500 && (frames<3 || meters<6);i++){
    M.tick(c)
    for(local ev=M.next(c);ev!=null;ev=M.next(c)) {
        if(ev.find("preview")==0) frames++
        else if(ev.find("mic")==0) meters++
        else if(ev.find("failed")==0) throw ev
    }
    GLib.usleep(10000)
}
M.free(c)
assert(frames>=3 && meters>=6)
// Start the same subprocess the voice panel uses, with a synthetic microphone.
local Worker=import("../src/worker.nut")
local Gio=import("Gio")
local child=Worker.spawn("voice")
local pipe=child.get_stdin_pipe()
local input=Gio.DataInputStream.new(child.get_stdout_pipe())
pipe.write_bytes(GLib.Bytes.new("{\"audio_tools\":true,\"test\":true,\"input_gain\":100}\n"),null)
local line=input.read_line(null)
pipe.close(null)
assert(child.wait_check(null))
assert(line!=null && sqgi.json.parse(line).mic.peak > -80)
print("Media package passed\n")
