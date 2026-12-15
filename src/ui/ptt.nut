// Window-local press and release. Never intercept typing in the message composer.
local Gtk = import("Gtk", "4.0")
local Gdk = import("Gdk", "4.0")
local names = ["F8", "F4", "F6", "F7", "F9", "F10", "F12", "Right Ctrl"]
local values = [Gdk.KEY_F8, Gdk.KEY_F4, Gdk.KEY_F6, Gdk.KEY_F7, Gdk.KEY_F9, Gdk.KEY_F10, Gdk.KEY_F12, Gdk.KEY_Control_R]
local KEY = 1, BUTTON = 2

function bind_window(win, voice) {
    local controller = Gtk.EventControllerKey.new()
    controller.set_propagation_phase(Gtk.PropagationPhase.capture)
    local held = null
    controller.connect("key-pressed", function(key, code, mods) {
        if (held != null && held == code) return true
        if (!voice.ptt_enabled() || !voice.is_connected()) return false
        local i = names.find(voice.ptt_key())
        if (i == null || key != values[i]) return false
        if (mods & (Gdk.ModifierType.alt_mask | Gdk.ModifierType.super_mask)) return false
        held = code
        voice.hold_ptt(KEY, true)
        return true
    })
    controller.connect("key-released", function(key, code, mods) {
        if (held != null && held == code) {
            held = null
            voice.hold_ptt(KEY, false)
        }
    })
    local release = function() {
        held = null
        voice.release_ptt()
    }
    win.connect("notify::is-active", function(...) { if (!win.is_active()) release() })
    win.connect("unmap", release)
    win.add_controller(controller)
    return controller
}

function bind_button(btn, voice) {
    local click = Gtk.GestureClick.new()
    click.set_button(1)
    click.set_propagation_phase(Gtk.PropagationPhase.capture)
    click.connect("pressed", function(...) { voice.hold_ptt(BUTTON, true) })
    local release = function(...) { voice.hold_ptt(BUTTON, false) }
    click.connect("released", release)
    click.connect("cancel", release)
    btn.connect("unmap", release)
    btn.add_controller(click)
    return click
}

return {names=names, bind_window=bind_window, bind_button=bind_button}
