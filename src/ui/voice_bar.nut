// src/ui/voice_bar.nut — Discord-style Voice Connected & Webcam/Desktop Stream Dock

local Gtk     = import("Gtk", "4.0")
local Gdk     = import("Gdk", "4.0")
local GLib    = import("GLib")
local W       = import("widgets.nut")
local PTT = import("ptt.nut")
local Audio = import("audio_panel.nut")
local Capture = import("../stream_capture.nut")

class VoiceBar {
    state = null
    voice = null

    root = null
    preview_box = null
    preview_pic = null
    preview_kind = null
    status_lbl = null
    chan_lbl = null
    talk_btn = null
    mic_meter = null
    mic_button = null
    mute_btn = null
    deaf_btn = null
    cam_btn = null
    screen_btn = null
    viewer = null
    remote_pic = null
    waiting = null

    constructor(app_state, voice_mgr) {
        state = app_state
        voice = voice_mgr

        root = Gtk.Box.new(Gtk.Orientation.vertical, 6)
        root.add_css_class("user-panel")
        root.set_visible(false)

        // Live preview thumbnail (shown when webcam or desktop stream is active)
        preview_box = Gtk.Box.new(Gtk.Orientation.vertical, 2)
        preview_box.set_visible(false)
        preview_pic = Gtk.Picture.new()
        preview_pic.set_size_request(220, 124)
        preview_pic.set_can_shrink(true)
        preview_pic.set_content_fit(Gtk.ContentFit.contain)
        preview_box.append(preview_pic)
        root.append(preview_box)

        // Header row: status + channel name + disconnect button
        local top = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
        local info = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        info.set_hexpand(true)

        status_lbl = W.make_label("Voice Connected", "user-panel-name", true)
        status_lbl.set_wrap(true)
        status_lbl.set_lines(3)
        status_lbl.set_max_width_chars(21)
        info.append(status_lbl)

        chan_lbl = W.make_label("", "user-panel-sub", true)
        chan_lbl.set_single_line_mode(true)
        info.append(chan_lbl)
        top.append(info)

        local self = this
        local hangup_btn = Gtk.Button.new_with_label("📞")
        hangup_btn.add_css_class("danger-btn")
        hangup_btn.set_tooltip_text("Disconnect Voice")
        hangup_btn.set_valign(Gtk.Align.center)
        hangup_btn.connect("clicked", function() {
            self.voice.leave_channel()
        })
        top.append(hangup_btn)
        root.append(top)

        talk_btn = Gtk.Button.new_with_label("Hold to Talk")
        talk_btn.set_tooltip_text("Press and hold to transmit your microphone")
        PTT.bind_button(talk_btn, voice)
        root.append(talk_btn)
        mic_button = Gtk.Button.new_with_label("Microphone")
        mic_button.add_css_class("flat")
        mic_button.set_tooltip_text("Microphone & Voice Diagnostics")
        mic_button.connect("clicked", function() { Audio.open(self.root.get_root(), self.voice) })
        root.append(mic_button)
        mic_meter = Gtk.ProgressBar.new()
        root.append(mic_meter)
        state.bus.on("mic_level", function(_) { self._mic_status() })

        // Control buttons row: Mute | Deafen | Webcam | Screen Share
        local btns = Gtk.Box.new(Gtk.Orientation.horizontal, 4)
        btns.set_homogeneous(true)

        mute_btn = Gtk.Button.new_with_label("🎙")
        mute_btn.add_css_class("secondary-btn")
        mute_btn.set_tooltip_text("Mute / Unmute Microphone")
        mute_btn.connect("clicked", function() { self.voice.toggle_mute() })
        btns.append(mute_btn)

        deaf_btn = Gtk.Button.new_with_label("🎧")
        deaf_btn.add_css_class("secondary-btn")
        deaf_btn.set_tooltip_text("Deafen")
        deaf_btn.connect("clicked", function() { self.voice.toggle_deafen() })
        btns.append(deaf_btn)

        cam_btn = Gtk.Button.new_with_label("📷")
        cam_btn.add_css_class("secondary-btn")
        cam_btn.set_tooltip_text("Toggle Webcam Stream")
        cam_btn.connect("clicked", function() { self._on_cam_click() })
        btns.append(cam_btn)

        root.append(btns)

        screen_btn = Gtk.Button.new_with_label("Share Screen")
        screen_btn.add_css_class("secondary-btn")
        screen_btn.set_tooltip_text("Stream Desktop (Go Live)")
        screen_btn.connect("clicked", function() { self.voice.toggle_screen_share() })
        root.append(screen_btn)

        // The worker only sends a small local preview.
        voice.on_preview_frame = function(kind, tex) {
            if (tex != null && (kind == "desktop" ? self.voice.screen_on : self.voice.camera_on)) {
                self.preview_kind = kind
                self.preview_pic.set_paintable(tex)
                self.preview_box.set_visible(true)
            }
        }

        state.bus.on("voice_ui_changed", function(_) { self.refresh() })
        state.bus.on("view_open", function(view) { self._open_video(view) })
        state.bus.on("view_frame", function(tex) {
            if (self.viewer == null) return
            self.remote_pic.set_paintable(tex)
            self.waiting.set_visible(false)
        })
        state.bus.on("view_closed", function(_) {
            local win = self.viewer
            self.viewer = self.remote_pic = self.waiting = null
            if (win != null) win.destroy()
        })
    }

    function _open_video(view) {
        if (viewer != null) { viewer.present(); return }
        local win = Gtk.Window.new()
        viewer = win
        PTT.bind_window(win, voice)
        win.set_title(state.get_display_name(view.uid, voice.guild_id) +
            (view.screen ? " · Screen share" : " · Webcam"))
        win.set_default_size(960, 540)
        win.set_transient_for(root.get_root())
        win.set_destroy_with_parent(true)
        local overlay = Gtk.Overlay.new()
        overlay.add_css_class("image-viewer")
        remote_pic = Gtk.Picture.new()
        remote_pic.set_content_fit(Gtk.ContentFit.contain)
        remote_pic.set_can_shrink(true)
        overlay.set_child(remote_pic)
        waiting = Gtk.Label.new("Waiting for video…")
        waiting.add_css_class("image-tools")
        waiting.set_halign(Gtk.Align.center)
        waiting.set_valign(Gtk.Align.center)
        overlay.add_overlay(waiting)
        local full = Gtk.Button.new_from_icon_name("view-fullscreen-symbolic")
        full.set_tooltip_text("Toggle fullscreen (F11)")
        full.set_halign(Gtk.Align.end)
        full.set_valign(Gtk.Align.end)
        full.set_margin_end(12)
        full.set_margin_bottom(12)
        local toggle = function() {
            if (win.is_fullscreen()) win.unfullscreen()
            else win.fullscreen()
        }
        full.connect("clicked", toggle)
        overlay.add_overlay(full)
        local keys = Gtk.EventControllerKey.new()
        keys.connect("key-pressed", function(key, code, mods) {
            if (key == Gdk.KEY_F11) { toggle(); return true }
            if (key != Gdk.KEY_Escape) return false
            if (win.is_fullscreen()) win.unfullscreen()
            else win.close()
            return true
        })
        win.add_controller(keys)
        local self = this
        win.connect("close-request", function() {
            self.voice.stop_viewing()
            return true
        })
        win.set_child(overlay)
        win.present()
    }

    function _on_cam_click() {
        if (voice.camera_on) {
            voice.toggle_webcam(null)
            return
        }
        local devs = Capture.list_video_devices()
        if (devs.len() == 0) {
            voice.set_status("No webcam detected")
            return
        }
        if (devs.len() == 1) {
            voice.toggle_webcam(devs[0])
            return
        }
        // Let user pick which /dev/video* camera to stream
        local pop = Gtk.Popover.new()
        local box = Gtk.Box.new(Gtk.Orientation.vertical, 4)
        box.set_margin_top(6)
        box.set_margin_bottom(6)
        box.set_margin_start(6)
        box.set_margin_end(6)
        box.append(W.make_label("Select Webcam", "member-group-title"))

        local self = this
        foreach (dev in devs) {
            local b = Gtk.Button.new_with_label("📷 " + dev)
            b.add_css_class("channel-row")
            local d_copy = dev
            b.connect("clicked", function() {
                pop.popdown()
                self.voice.toggle_webcam(d_copy)
            })
            box.append(b)
        }
        pop.set_child(box)
        W.attach_popover(pop, cam_btn)
        pop.popup()
    }

    function _mic_status() {
        mic_meter.set_fraction(Audio.fraction(voice.mic))
        local label = "🎙  " + voice.input_status()
        if (mic_button.get_label() != label) mic_button.set_label(label)
    }

    function refresh() {
        _mic_status()
        talk_btn.set_visible(voice.ptt_enabled())
        talk_btn.set_sensitive(voice.is_connected() && voice.encrypted && !voice.muted && !voice.deafened &&
                               !voice.server_muted && !voice.suppressed)
        talk_btn.set_label(voice.ptt_held ? "Talking · Release to stop" : "Hold to Talk")
        _set_active_style(talk_btn, voice.ptt_held != 0, false)
        local active = voice.channel_id != null || voice.failed
        foreach (btn in [mute_btn, deaf_btn, cam_btn, screen_btn]) btn.set_sensitive(voice.is_connected())
        if ((preview_kind == "webcam" && (!voice.camera_on || voice.screen_ready)) ||
            (preview_kind == "desktop" && !voice.screen_on)) {
            preview_kind = null
            preview_pic.set_paintable(null)
        }
        local picker = GLib.getenv("WAYLAND_DISPLAY") != null || GLib.getenv("XDG_SESSION_TYPE") == "wayland"
        local action = picker ? "Share Screen" : "Share Entire Screen"
        if (voice.screen_on) action = voice.screen_ready ? "Stop Sharing" : "Cancel Sharing"
        screen_btn.set_label(action)
        screen_btn.set_tooltip_text(action)
        root.set_visible(active)
        if (!active) {
            preview_box.set_visible(false)
            return
        }

        status_lbl.set_label(voice.status_text)
        status_lbl.set_tooltip_text(voice.status_text)
        chan_lbl.set_label(voice.channel_name != "" ? ("🔊 " + voice.channel_name) : "Click the channel to retry")

        preview_box.set_visible(preview_kind != null)

        mute_btn.set_label(voice.muted ? "🔇" : "🎙")
        _set_active_style(mute_btn, voice.muted, true)

        deaf_btn.set_label(voice.deafened ? "🔕" : "🎧")
        _set_active_style(deaf_btn, voice.deafened, true)

        _set_active_style(cam_btn, voice.camera_on, false)
        _set_active_style(screen_btn, voice.screen_on, voice.screen_ready)
    }

    function _set_active_style(btn, is_on, is_danger) {
        btn.remove_css_class("primary-btn")
        btn.remove_css_class("danger-btn")
        btn.remove_css_class("secondary-btn")
        if (is_on) btn.add_css_class(is_danger ? "danger-btn" : "primary-btn")
        else btn.add_css_class("secondary-btn")
    }
}

return {
    VoiceBar = VoiceBar,
}
