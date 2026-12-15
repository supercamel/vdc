// Keep platform tray services out of GTK's main loop. Losing a tray must
// never leave the app running with no way to restore the window.
local Gio = import("Gio")
local Worker = import("worker.nut")

class Tray {
    window = null
    child = null
    ready = false
    quitting = false

    constructor(win) {
        window = win
        local self = this
        try {
            child = Worker.spawn("tray")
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
