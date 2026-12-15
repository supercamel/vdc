// The local test worker has no connection to a call and gets no voice credentials.
local Gtk = import("Gtk", "4.0")
local PTT = import("ptt.nut")
local W = import("widgets.nut")

function fraction(reading) {
    if (reading == null || reading.peak < -60) return 0.0
    return (reading.peak + 60) / 60.0
}

function open(parent, voice) {
    local state = voice.state
    local win = Gtk.Window.new()
    win.set_title("Microphone & Voice Diagnostics")
    win.set_default_size(406, -1)
    win.set_transient_for(parent)
    win.set_destroy_with_parent(true)
    win.set_modal(true)
    local box = Gtk.Box.new(Gtk.Orientation.vertical, 10)
    box.set_margin_top(18)
    box.set_margin_bottom(18)
    box.set_margin_start(20)
    box.set_margin_end(20)
    win.set_child(box)

    PTT.bind_window(win, voice)
    local mode = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
    local ptt = Gtk.CheckButton.new_with_label("Push to Talk")
    ptt.set_active(voice.ptt_enabled())
    ptt.set_hexpand(true)
    mode.append(ptt)
    local key = Gtk.DropDown.new_from_strings(PTT.names)
    local index = PTT.names.find(voice.ptt_key())
    key.set_selected(index == null ? 0 : index)
    key.set_sensitive(ptt.get_active())
    mode.append(key)
    box.append(mode)
    local explain = W.make_label("Hold the key while VDC has focus, or hold the talk button in the call controls.", "user-panel-sub")
    explain.set_wrap(true)
    explain.set_max_width_chars(45)
    box.append(explain)
    local apply_mode = function(...) {
        key.set_sensitive(ptt.get_active())
        voice.set_ptt(ptt.get_active(), PTT.names[key.get_selected()])
    }
    ptt.connect("toggled", apply_mode)
    key.connect("notify::selected", apply_mode)
    box.append(Gtk.Separator.new(Gtk.Orientation.horizontal))
    box.append(W.make_label("Input Device", "guild-title"))
    local choices = Gtk.Box.new(Gtk.Orientation.vertical, 0)
    choices.append(W.make_label("Finding microphones…"))
    box.append(choices)
    local gain = Gtk.Scale.new_with_range(Gtk.Orientation.horizontal, 1, 400, 1)
    gain.set_value(state.config.get("input_gain", 100))
    local title = W.make_label("Input Volume", "guild-title")
    box.append(title)
    box.append(gain)
    box.append(Gtk.Separator.new(Gtk.Orientation.horizontal))
    local source = W.make_label("", null, true)
    source.set_max_width_chars(40)
    box.append(source)
    local level = Gtk.ProgressBar.new()
    box.append(level)
    local labels = W.make_label("")
    box.append(labels)
    local status = W.make_label("", "guild-title")
    status.set_wrap(true)
    box.append(status)
    local sent = W.make_label("")
    box.append(sent)
    local hint = W.make_label("")
    hint.set_wrap(true)
    hint.set_max_width_chars(42)
    box.append(hint)
    local test = Gtk.Button.new_with_label("Test Microphone · 15 seconds")
    test.add_css_class("primary-btn")
    box.append(test)
    local device = state.config.get("input_device", "")
    local worker = null, probe = null, sample = null, note = null
    local stop = function() {
        if (worker != null) worker.close()
        worker = sample = null
    }
    local refresh = function(_) {
        local live = voice.is_connected() && voice.encrypted
        if (live && worker != null) stop()
        local reading = worker != null ? sample : voice.mic
        local name = reading != null && reading.source != "" ? reading.source : "Input level"
        source.set_label(name)
        source.set_tooltip_text(name)
        title.set_label("Input Volume  ·  " + gain.get_value().tointeger() + "%")
        level.set_fraction(fraction(reading))
        labels.set_label(reading == null ? (live && voice.input_closed() ? "Microphone off" : "Waiting for input") :
            "Peak " + reading.peak + " dBFS    ·    RMS " + reading.rms + " dBFS")
        status.set_label(worker != null ? "Local microphone test" : voice.input_status())
        sent.set_visible(live && voice.mic != null)
        if (live && voice.mic != null)
            sent.set_label("Encrypted audio    " + voice.mic.rate + " packets/s    ·    " + voice.mic.sent + " sent")
        local info = live ? "Counts show packets sent from this device. They cannot confirm playback on another device." :
            "Test locally without joining a call. No audio is saved, played or sent."
        if (reading != null && reading.peak >= -1) info = "Input is clipping or close to it. Reduce input volume."
        else if (reading != null && reading.peak < -65) info = "Very quiet input. Speak, check your mic mute switch or choose another input."
        hint.set_label(note != null && !live ? note : info)
        test.set_visible(!live)
        test.set_label(worker == null ? "Test Microphone · 15 seconds" : "Stop Test")
    }
    local change = function() {
        note = null
        local value = gain.get_value().tointeger()
        if (worker != null) worker.send({input_gain=value})
        voice.set_input(device, value)
        refresh(null)
    }
    gain.connect("value-changed", change)
    test.connect("clicked", function() {
        if (worker != null) { stop(); refresh(null); return }
        if (voice.is_connected() && voice.encrypted) return
        note = null
        worker = voice.make_connection(function(msg) {
            if ("mic" in msg) sample = msg.mic
            if ("finished" in msg || "error" in msg) {
                note = msg.get("error", "Local test finished.")
                stop()
            }
            refresh(null)
        })
        worker.connect({audio_tools=true, test=true, input_device=device, input_gain=gain.get_value().tointeger()})
        refresh(null)
    })
    state.bus.on("mic_level", refresh)
    state.bus.on("voice_ui_changed", refresh)
    win.connect("unmap", function() {
        state.bus.off("mic_level", refresh)
        state.bus.off("voice_ui_changed", refresh)
        stop()
        if (probe != null) probe.close()
        probe = null
    })
    refresh(null)
    win.present()
    probe = voice.make_connection(function(msg) {
        if (!("devices" in msg) && !("error" in msg)) return
        probe.close()
        probe = null
        W.clear_box(choices)
        local names = ["System Default"], ids = [""]
        foreach (d in msg.get("devices", [])) {
            ids.append(d.id)
            names.append(d.name)
        }
        if (ids.find(device) == null) { names.append("Saved microphone unavailable"); ids.append(device) }
        local choice = Gtk.DropDown.new_from_strings(names)
        choice.set_selected(ids.find(device))
        choice.connect("notify::selected", function(...) {
            local index = choice.get_selected()
            if (index >= ids.len() || ids[index] == device) return
            stop()
            device = ids[index]
            change()
        })
        choices.append(choice)
        if ("error" in msg) choices.append(W.make_label(msg.error, "error", true))
    })
    probe.connect({audio_tools=true})
    return win
}

return {open=open, fraction=fraction}
