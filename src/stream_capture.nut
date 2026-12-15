// Re-scan on each click so USB cameras can be hot-plugged. Linux also exposes
// codec and metadata nodes with video names, which cannot capture frames.
local Gio = import("Gio")
local GLib = import("GLib")

function list_video_devices() {
    if (import("system").os.name == "windows") return ["default"]
    local devices = []
    local root = "/sys/class/video4linux"
    if (!GLib.file_test(root, GLib.FileTest.is_dir)) return devices
    local en = Gio.File.new_for_path(root).enumerate_children("standard::name", Gio.FileQueryInfoFlags.none, null)
    while (true) {
        local info = en.next_file(null)
        if (info == null) break
        local name = info.get_name()
        if (!regexp(@"video[0-9]+").match(name)) continue
        try {
            local dir = root + "/" + name
            local dev = strip(GLib.file_get_contents(dir + "/dev"))
            local db = "/run/udev/data/c" + dev
            local props = GLib.file_test(db, GLib.FileTest.is_regular) ? GLib.file_get_contents(db) : ""
            if (props.find("E:ID_V4L_CAPABILITIES=") != null) {
                if (props.find(":capture:") == null) continue
            } else if (strip(GLib.file_get_contents(dir + "/index")) != "0") continue
            devices.append("/dev/" + name)
        } catch (e) { /* device disconnected during enumeration */ }
    }
    devices.sort()
    return devices
}

return {list_video_devices = list_video_devices}
