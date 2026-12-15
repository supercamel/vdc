// Keep platform tray services out of GTK's main loop. Losing a tray must
// never leave the app running with no way to restore the window.
local Gio = import("Gio")
local GLib = import("GLib")
local source = GLib.path_get_dirname(GLib.path_get_dirname(__FILE__))

class Tray {
    window = null
    child = null
    ready = false
    quitting = false

    constructor(win) {
        window = win
        local windows = import("system").os.name == "windows"
        local root = import("system").paths.app_share
        if (root == null || root == "") root = source
        local script = GLib.build_filenamev([root, "native", "tray.py"])
        local python = windows ? GLib.getenv("VDC_PYTHON") : "/usr/bin/python3"
        if (python == null) python = GLib.getenv("PISSCHORD_PYTHON")
        if (python == null) python = "python.exe"
        if (!GLib.file_test(script, GLib.FileTest.is_regular)) return
        local launcher = Gio.SubprocessLauncher.new(Gio.SubprocessFlags.stdin_pipe | Gio.SubprocessFlags.stdout_pipe)
        if (GLib.getenv("APPDIR") != null || windows) {
            foreach (key in ["LD_LIBRARY_PATH", "GI_TYPELIB_PATH", "GIO_MODULE_DIR", "GIO_EXTRA_MODULES", "GSETTINGS_SCHEMA_DIR"])
                launcher.unsetenv(key)
        }
        local self = this
        try {
            child = launcher.spawnv([python, "-B", script])
            local input = Gio.DataInputStream.new(child.get_stdout_pipe())
            local read = async function() {
                while (self.child != null) {
                    local line = await input.read_line_async(0)
                    if (self.child == null) return
                    if (line == null) break
                    self.event(strip(line))
                }
                self.event("unavailable")
            }
            read().catch(function(_) { self.event("unavailable") })
        } catch (e) {
            print("[tray] Could not start the tray helper. " + e + "\n")
        }
    }

    function event(action) {
        if (quitting) return
        if (action == "ready") ready = true
        else if (action == "unavailable") {
            ready = false
            if (!window.get_visible()) window.present()
        } else if (action == "show") window.present()
        else if (action == "hide" && ready) window.set_visible(false)
        else if (action == "quit") {
            quitting = true
            window.close()
        }
    }

    function close_to_tray(enabled) {
        if (enabled && ready && !quitting) {
            window.set_visible(false)
            return true
        }
        quitting = true
        if (child != null) {
            try { child.get_stdin_pipe().close(null) } catch (e) {}
            child = null
        }
        return false
    }
}

return {Tray=Tray}
