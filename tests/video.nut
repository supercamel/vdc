// Synthetic moving test pattern, H.264 with silent AAC audio. Exercise the
// actual Play button and require decoded frames, not just installed codecs.
local GLib = import("GLib")
local Gtk = import("Gtk", "4.0")
local Adw = import("Adw", "1")
local Gst = import("Gst")
Gst.init(null)
Adw.init()
local Player = import("../src/ui/media_player.nut")
local path = GLib.canonicalize_filename(GLib.path_get_dirname(__FILE__) + "/fixtures/clip.mp4", null)
local win = Gtk.Window.new()
local box = Gtk.Box.new(Gtk.Orientation.vertical, 0)
win.set_child(box)
win.present()

function play(file) {
    local loader = {download_file=function(url, ext, done) {
        assert(ext == "mp4")
        done(file, null)
    }}
    local card = Player.build_video_player("offline", "test.MP4", 0, loader, win)
    box.append(card)
    card.get_first_child().get_last_child().get_prev_sibling().emit("clicked")
    return card
}

// Keep GTK's main context running while both players dispatch their events.
local loop = GLib.MainLoop.new(null, false)
local stream = null, invalid = null, broken = null
local frames = 0, polls = 0, error = null
sqgi.timeout_add(50, function() {
    try {
        if (stream == null) {
            stream = play(path).get_last_child().get_first_child().get_media_stream()
            stream.connect("invalidate-contents", function() { frames++ })
            return true
        }
        if (stream.get_error() != null) throw stream.get_error().tostring()
        if (++polls >= 300) throw "MP4 playback stalled"
        if (frames < 2 || !stream.has_audio() || !stream.has_video()) return true
        if (broken == null) {
            local image = stream.get_current_image()
            assert(image.get_intrinsic_width() == 96 && image.get_intrinsic_height() == 64)
            // Supply a readable non-media file and check the fallback action.
            invalid = play(GLib.canonicalize_filename(__FILE__, null))
            broken = invalid.get_last_child().get_first_child()
            return true
        }
        if (broken.get_media_stream().get_error() == null) return true
        assert(!broken.get_visible() && invalid.get_last_child().get_last_child().get_visible())
        assert(invalid.get_first_child().get_last_child().get_tooltip_text() == "Open in external player")
        win.destroy()
        assert(!stream.get_playing())
    } catch (e) { error = e }
    loop.quit()
    return false
})
loop.run()
if (error != null) throw error
print("MP4 playback passed\n")
