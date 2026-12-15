// Both source and installed builds run workers with their own SQGI runtime.
local GLib=import("GLib")
local Gio=import("Gio")
local system=import("system")
local paths=system.paths
local root=paths.app_share
if(root==null || root=="") root=GLib.path_get_dirname(GLib.path_get_dirname(__FILE__))

function spawn_worker(name) {
    local script=GLib.build_filenamev([root,"workers",name+".nut"])
    if(!GLib.file_test(script,GLib.FileTest.is_regular))
        script=GLib.build_filenamev([root,"src","workers",name+".nut"])
    local launcher=Gio.SubprocessLauncher.new(Gio.SubprocessFlags.stdin_pipe | Gio.SubprocessFlags.stdout_pipe)
    local native_dir=GLib.getenv("VDC_NATIVE_DIR")
    local windows=system.os.name=="windows"
    if(native_dir!=null) {
        foreach(key in ["GI_TYPELIB_PATH",windows?"PATH":"LD_LIBRARY_PATH"]) {
            local old=GLib.getenv(key)
            local dirs=key=="LD_LIBRARY_PATH"?native_dir+":"+native_dir+"/dave/lib":native_dir
            launcher.setenv(key,dirs+(old==null?"":(windows?";":":")+old),true)
        }
    }
    if(windows) {
        local bin=native_dir!=null?native_dir:GLib.path_get_dirname(paths.executable)
        launcher.setenv("VDC_CODEC_DIR",bin,true)
    }
    return launcher.spawnv([paths.executable,script])
}
return {spawn=spawn_worker}
