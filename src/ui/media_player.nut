// src/ui/media_player.nut — Inline GStreamer Audio & Video Players for GTK 4

local Gtk  = import("Gtk", "4.0")
local Gio  = import("Gio")
local Gst  = import("Gst")
local MD   = import("../markdown.nut")
local W    = import("widgets.nut")

// The Linux "bad" plugin set includes a GTK 3 sink. Loading it into GTK 4
// registers conflicting widget types before GtkVideo can render a frame.
if (Gst.is_initialized()) {
    local legacy = Gst.ElementFactory.find("gtkwaylandsink")
    if (legacy != null) legacy.set_rank(0)
}

function _ext_from_filename(fname, fallback) {
    if (fname == null) return fallback
    local low = fname.tolower()
    local dot = null
    for (local i = low.len() - 1; i >= 0; i--) {
        if (low[i] == '.') { dot = i; break }
    }
    if (dot != null && dot + 1 < low.len()) {
        local ext = low.slice(dot + 1)
        if (ext.len() <= 6) return ext
    }
    return fallback
}

function _format_duration_sec(sec) {
    if (sec == null || sec < 0) return "0:00"
    local total = sec.tointeger()
    local m = total / 60
    local s = total % 60
    return format("%d:%02d", m, s)
}

function _file_uri(path) {
    return Gio.File.new_for_path(path).get_uri()
}

// Inline GStreamer playbin audio player (MP3, OGG/Opus voice notes, WAV, FLAC, M4A)
function build_audio_player(url, filename, size_bytes, media) {
    local card = Gtk.Box.new(Gtk.Orientation.vertical, 6)
    card.add_css_class("attach-card")
    card.set_halign(Gtk.Align.start)
    card.set_size_request(360, -1)

    // Top row: icon + filename + size + external open
    local top = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    top.append(Gtk.Label.new("🎵"))

    local title_lbl = W.make_label(filename != null ? filename : "Audio", "embed-title", true)
    title_lbl.set_hexpand(true)
    top.append(title_lbl)

    if (size_bytes != null && size_bytes > 0) {
        top.append(W.make_label(MD.format_file_size(size_bytes), "msg-time"))
    }

    local ext_btn = Gtk.Button.new_with_label("↗")
    ext_btn.add_css_class("icon-btn")
    ext_btn.set_tooltip_text("Open in external player")
    ext_btn.connect("clicked", function() { W.open_uri(url) })
    top.append(ext_btn)
    card.append(top)

    // Controls row: Play/Pause + Seek bar + Time + Mute
    local ctrl = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    local play_btn = Gtk.Button.new_with_label("▶")
    play_btn.add_css_class("primary-btn")
    play_btn.set_valign(Gtk.Align.center)
    ctrl.append(play_btn)

    local scale = Gtk.Scale.new_with_range(Gtk.Orientation.horizontal, 0.0, 100.0, 1.0)
    scale.set_draw_value(false)
    scale.set_hexpand(true)
    scale.set_valign(Gtk.Align.center)
    ctrl.append(scale)

    local time_lbl = W.make_label("0:00 / 0:00", "msg-time")
    time_lbl.set_valign(Gtk.Align.center)
    ctrl.append(time_lbl)

    local mute_btn = Gtk.Button.new_with_label("🔊")
    mute_btn.add_css_class("icon-btn")
    mute_btn.set_valign(Gtk.Align.center)
    ctrl.append(mute_btn)
    card.append(ctrl)

    // GStreamer player state
    local player = null
    local local_path = null
    local loading = false
    local playing = false
    local muted = false
    local duration_ns = 0
    local poll_id = 0
    local updating_scale = false
    local get_play = W.weak_object(play_btn)
    local get_scale = W.weak_object(scale)
    local get_mute = W.weak_object(mute_btn)

    local stop_poll = function() {
        if (poll_id != 0) {
            try { sqgi.source_remove(poll_id) } catch (e) {}
            poll_id = 0
        }
    }

    local cleanup = function() {
        stop_poll()
        playing = false
        if (player != null) {
            try { player.set_state(Gst.State["null"]) } catch (e) {}
            player = null
        }
        get_play().set_label("▶")
    }

    local start_poll = function() {
        stop_poll()
        poll_id = sqgi.timeout_add(250, function() {
            if (player == null || !playing) {
                poll_id = 0
                return false
            }
            try {
                local dres = player.query_duration(Gst.Format.time)
                if (typeof(dres) == "array" && dres.len() >= 2 && dres[0] && dres[1] > 0) {
                    duration_ns = dres[1]
                }
                local pres = player.query_position(Gst.Format.time)
                if (typeof(pres) == "array" && pres.len() >= 2 && pres[0]) {
                    local pos_ns = pres[1]
                    local pos_s = pos_ns / 1000000000.0
                    local dur_s = duration_ns / 1000000000.0
                    time_lbl.set_label(_format_duration_sec(pos_s) + " / " + _format_duration_sec(dur_s))
                    if (duration_ns > 0) {
                        updating_scale = true
                        scale.set_value((pos_ns * 100.0) / duration_ns)
                        updating_scale = false
                        // End of track detection
                        if (pos_ns >= duration_ns - 250000000) {
                            player.set_state(Gst.State.ready)
                            playing = false
                            get_play().set_label("▶")
                            updating_scale = true
                            scale.set_value(0.0)
                            updating_scale = false
                            poll_id = 0
                            return false
                        }
                    }
                }
            } catch (e) {}
            return true
        })
    }

    local start_playback = function(path) {
        if (player == null) {
            player = Gst.ElementFactory.make("playbin", null)
            if (player == null) {
                time_lbl.set_label("GStreamer error")
                return
            }
            player.set_property("uri", _file_uri(path))
            player.set_property("mute", muted)
        }
        player.set_state(Gst.State.playing)
        playing = true
        get_play().set_label("⏸")
        start_poll()
    }

    play_btn.connect("clicked", function() {
        if (loading) return
        if (playing && player != null) {
            player.set_state(Gst.State.paused)
            playing = false
            get_play().set_label("▶")
            stop_poll()
            return
        }
        if (local_path != null) {
            start_playback(local_path)
            return
        }
        loading = true
        get_play().set_label("⏳")
        time_lbl.set_label("Loading...")
        local ext = _ext_from_filename(filename, "ogg")
        media.download_file(url, ext, function(path, err) {
            loading = false
            local button = get_play()
            if (button == null) return
            if (path == null) {
                button.set_label("▶")
                time_lbl.set_label("Load failed")
                return
            }
            local_path = path
            if (button.get_mapped()) start_playback(path)
            else button.set_label("▶")
        })
    })

    scale.connect("value-changed", function() {
        if (updating_scale || player == null || duration_ns <= 0) return
        local pct = get_scale().get_value() / 100.0
        local target_ns = (duration_ns * pct).tointeger()
        try {
            player.seek_simple(Gst.Format.time, Gst.SeekFlags.flush | Gst.SeekFlags.key_unit, target_ns)
        } catch (e) {}
    })

    mute_btn.connect("clicked", function() {
        muted = !muted
        get_mute().set_label(muted ? "🔇" : "🔊")
        if (player != null) {
            try { player.set_property("mute", muted) } catch (e) {}
        }
    })

    card.connect("unmap", function() {
        cleanup()
    })

    return card
}

function video_view(path, inline) {
    local box = Gtk.Box.new(Gtk.Orientation.vertical, 6)
    local video = Gtk.Video.new_for_filename(path)
    video.set_autoplay(true)
    video.set_hexpand(true)
    video.set_vexpand(true)
    if (inline) video.set_size_request(420, 250)
    box.append(video)
    local stream = video.get_media_stream()
    local get_stream = W.weak_object(stream)
    local get_video = W.weak_object(video)
    local status = W.make_label("Can’t play this video here. Try opening it in another player.", "chat-header-topic")
    status.set_wrap(true)
    status.set_max_width_chars(44)
    box.append(status)
    local check = function(...) {
        local failed = get_stream().get_error() != null
        status.set_visible(failed)
        get_video().set_visible(!failed)
    }
    stream.connect("notify::error", check)
    check()
    box.connect("unmap", function() { stream.pause() })
    return box
}

function open_button(path) {
    local open = Gtk.Button.new_with_label("↗")
    open.add_css_class("icon-btn")
    open.set_tooltip_text("Open in external player")
    open.connect("clicked", function() { W.open_uri(_file_uri(path)) })
    return open
}

function _open_video_theater(parent_win, local_path, title) {
    local win = Gtk.Window.new()
    win.set_title(title != null ? title : "Video Player")
    win.set_default_size(900, 560)
    if (parent_win != null) win.set_transient_for(parent_win)

    local view = video_view(local_path, false)
    local open = open_button(local_path)
    open.set_halign(Gtk.Align.end)
    view.append(open)
    win.set_child(view)
    win.present()
}

// Inline GStreamer-backed Gtk.Video player (MP4, WebM, MOV, MKV) with lazy click-to-load
function build_video_player(url, filename, size_bytes, media, parent_win) {
    local container = Gtk.Box.new(Gtk.Orientation.vertical, 6)
    container.add_css_class("attach-card")
    container.set_halign(Gtk.Align.start)
    container.set_size_request(380, -1)

    local get_container = W.weak_object(container)

    local show_preview = function() {
        W.clear_box(container)

        local top = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
        top.append(Gtk.Label.new("🎬"))

        local info = Gtk.Box.new(Gtk.Orientation.vertical, 2)
        info.set_hexpand(true)
        info.append(W.make_label(filename != null ? filename : "Video", "embed-title", true))
        local sub = (size_bytes != null && size_bytes > 0)
            ? (MD.format_file_size(size_bytes) + " • GStreamer Video")
            : "GStreamer Video"
        info.append(W.make_label(sub, "msg-time"))
        top.append(info)

        local play_btn = Gtk.Button.new_with_label("▶ Play")
        play_btn.add_css_class("primary-btn")
        play_btn.set_valign(Gtk.Align.center)
        top.append(play_btn)

        local ext_btn = Gtk.Button.new_with_label("↗")
        ext_btn.add_css_class("icon-btn")
        ext_btn.set_valign(Gtk.Align.center)
        ext_btn.set_tooltip_text("Open in external player")
        ext_btn.connect("clicked", function() { W.open_uri(url) })
        top.append(ext_btn)

        container.append(top)

        local status_lbl = W.make_label("", "msg-time")
        status_lbl.set_visible(false)
        container.append(status_lbl)

        local get_play = W.weak_object(play_btn)
        play_btn.connect("clicked", function() {
            get_play().set_sensitive(false)
            get_play().set_label("⏳ Loading...")
            status_lbl.set_label("Buffering video to local cache...")
            status_lbl.set_visible(true)

            local ext = _ext_from_filename(filename, "mp4")
            // The local copy may be handed to the system's video player.
            if (["mp4", "webm", "mov", "mkv", "m4v"].find(ext) == null) ext = "mp4"
            media.download_file(url, ext, function(local_path, err) {
                local target = get_container()
                if (target == null) return
                if (local_path == null) {
                    get_play().set_sensitive(true)
                    get_play().set_label("▶ Retry")
                    status_lbl.set_label("Failed to load video: " + (err != null ? err : "unknown error"))
                    return
                }

                W.clear_box(target)

                local header = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
                local nlbl = W.make_label("🎬 " + (filename != null ? filename : "Video"), "embed-field-name", true)
                nlbl.set_hexpand(true)
                header.append(nlbl)

                local view = video_view(local_path, true)
                local stream = view.get_first_child().get_media_stream()
                local popout_btn = Gtk.Button.new_with_label("⛶ Theater")
                popout_btn.add_css_class("msg-action-btn")
                popout_btn.connect("clicked", function() {
                    stream.pause()
                    _open_video_theater(parent_win, local_path, filename)
                })
                header.append(popout_btn)
                header.append(open_button(local_path))
                target.append(header)
                target.append(view)
            })
        })
    }

    show_preview()
    return container
}

return {
    open_video_theater = _open_video_theater,
    build_audio_player = build_audio_player,
    build_video_player = build_video_player,
}
