local GLib=import("GLib")
local Vdc=import("Vdc","1.0")
local system=import("system")
local root=system.paths.app_share
if(root==null || root=="") root=GLib.path_get_dirname(GLib.path_get_dirname(GLib.path_get_dirname(__FILE__)))
local icon=system.os.name=="windows"?"vdc.ico":"org.vdc.client.png"
Vdc.tray(GLib.build_filenamev([root,"images",icon]))
local loop=GLib.MainLoop.new(null,false)
sqgi.timeout_add(35,function() {
    if(Vdc.input()=="EOF") {loop.quit();return false}
    for(local msg=Vdc.tray_event();msg!=null;msg=Vdc.tray_event()) {
        print(msg+"\n")
        stdout.flush()
    }
    return true
})
loop.run()
