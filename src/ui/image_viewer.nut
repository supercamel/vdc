// Fullscreen, borderless viewer shared by attachments and embedded images.
local Animation = import("animation.nut")
local Gtk = import("Gtk", "4.0")
local Gdk = import("Gdk", "4.0")
local GLib = import("GLib")
local W = import("widgets.nut")

function suggested_name(url, filename) {
    local name = filename
    if (name == null || name == "") {
        local parts = split(url, "?#")
        name = parts.len() ? GLib.path_get_basename(parts[0]) : "image"
        try { name = GLib.uri_unescape_string(name, null) } catch (e) {}
    }
    if (name == null || name == "" || name == "." || name == "..") return "image"
    // Treat both path separators as untrusted on every platform.
    local pieces = split(name, "/\\")
    if (pieces.len() == 0) return "image"
    name = pieces.top()
    if (name == "." || name == "..") return "image"
    return name
}

function open_viewer(parent, media, url, texture, filename = null, animation = null) {
    local name = suggested_name(url, filename)
    local win = Gtk.Window.new()
    win.set_title(name)
    win.set_decorated(false)
    win.set_modal(true)
    if (parent != null) {
        win.set_transient_for(parent)
        win.set_destroy_with_parent(true)
    }
    local overlay = Gtk.Overlay.new()
    overlay.add_css_class("image-viewer")
    local scroll = Gtk.ScrolledWindow.new()
    local pic = Gtk.Picture.new_for_paintable(texture)
    if (animation != null && !animation.is_static_image()) Animation.animate(pic, animation, true)
    pic.set_content_fit(Gtk.ContentFit.contain)
    pic.set_can_shrink(true)
    pic.set_hexpand(true)
    pic.set_vexpand(true)
    pic.set_cursor_from_name("zoom-in")
    scroll.set_child(pic)
    overlay.set_child(scroll)

    local tools = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
    tools.set_halign(Gtk.Align.end)
    tools.set_valign(Gtk.Align.start)
    tools.set_margin_top(14)
    tools.set_margin_end(14)
    tools.add_css_class("image-tools")
    local zoom = Gtk.Button.new_with_label("Zoom in")
    local save = Gtk.Button.new_with_label("Save As…")
    save.set_tooltip_text("Save original image (Ctrl+S)")
    local close = Gtk.Button.new_from_icon_name("window-close-symbolic")
    close.set_tooltip_text("Close (Esc)")
    foreach (btn in [zoom, save, close]) {
        btn.add_css_class("flat")
        tools.append(btn)
    }
    overlay.add_overlay(tools)

    local status = Gtk.Label.new("")
    status.add_css_class("image-tools")
    status.set_halign(Gtk.Align.center)
    status.set_valign(Gtk.Align.end)
    status.set_margin_bottom(18)
    status.set_visible(false)
    overlay.add_overlay(status)

    local enlarged = false
    local get_window = W.weak_object(win)
    local get_scroll = W.weak_object(scroll)
    local get_picture = W.weak_object(pic)
    local get_zoom = W.weak_object(zoom)
    local get_save = W.weak_object(save)
    local toggle_zoom = function() {
        local picture = get_picture()
        enlarged = !enlarged
        if (enlarged) {
            local viewport = get_scroll()
            local scale = (2.0 * viewport.get_width()) / texture.get_width()
            local sy = (2.0 * viewport.get_height()) / texture.get_height()
            if (sy < scale) scale = sy
            if (scale < 1) scale = 1.0
            picture.set_size_request((texture.get_width() * scale).tointeger(), (texture.get_height() * scale).tointeger())
        } else picture.set_size_request(-1, -1)
        picture.set_cursor_from_name(enlarged ? "zoom-out" : "zoom-in")
        get_zoom().set_label(enlarged ? "Fit to screen" : "Zoom in")
    }
    local click = Gtk.GestureClick.new()
    click.set_button(1)
    click.connect("released", function(count, x, y) { if (count == 1) toggle_zoom() })
    pic.add_controller(click)
    zoom.connect("clicked", toggle_zoom)
    close.connect("clicked", function() { get_window().close() })

    local save_as = function() {
        local button = get_save()
        if (!button.get_sensitive()) return
        local dialog = Gtk.FileDialog.new()
        dialog.set_title("Save Image As")
        dialog.set_initial_name(name)
        status.set_visible(false)
        button.set_sensitive(false)
        dialog.save(get_window(), null, function(source, result) {
            local file = null
            try { file = source.save_finish(result) } catch (e) {}
            if (file == null) { button.set_sensitive(true); return }
            local done = function(message) {
                button.set_sensitive(true)
                status.set_label(message)
                status.set_visible(true)
            }
            local write = async function() {
                await media.save_image(url, file)
                done("Saved " + file.get_basename())
            }
            write().catch(function(e) { done("Could not save image. Check the folder and try again.") })
        })
    }
    save.connect("clicked", save_as)
    local keys = Gtk.EventControllerKey.new()
    keys.connect("key-pressed", function(key, code, mods) {
        if (key == Gdk.KEY_Escape) { get_window().close(); return true }
        if ((mods & Gdk.ModifierType.control_mask) && (key == Gdk.KEY_s || key == Gdk.KEY_S)) {
            save_as()
            return true
        }
        return false
    })
    win.add_controller(keys)
    win.set_child(overlay)
    win.fullscreen()
    win.present()
    return win
}

return {open_viewer = open_viewer, suggested_name = suggested_name}
