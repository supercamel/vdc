local GLib = import("GLib")
local Gtk = import("Gtk", "4.0")
local APP_ID = "org.vdc.client"

// GTK periodically checks every theme under every search path on the UI
// thread. Keep those lookups local even when the checkout is on a share.
function local_icon_dir(dir) {
    local name = APP_ID + ".png"
    local cache = GLib.build_filenamev([GLib.get_user_cache_dir(), "pisschord", "icons"])
    local target = GLib.build_filenamev([cache, name])
    try {
        if (GLib.mkdir_with_parents(cache, 448) != 0) return dir
        local image = GLib.file_get_contents(GLib.build_filenamev([dir, name]))
        if (!GLib.file_test(target, GLib.FileTest.is_regular) || GLib.file_get_contents(target) != image) {
            if (!GLib.file_set_contents(target, image, image.len())) return dir
        }
        return cache
    } catch (e) {
        return dir
    }
}

function register_icon(win) {
    local theme = Gtk.IconTheme.get_for_display(win.get_display())
    local share = import("system").paths.app_share
    local source = GLib.path_get_dirname(GLib.path_get_dirname(__FILE__))
    foreach (root in [share, source]) {
        if (root == null || root == "") continue
        local dir = GLib.build_filenamev([root, "images"])
        if (GLib.file_test(dir + "/" + APP_ID + ".png", GLib.FileTest.is_regular)) {
            theme.add_search_path(local_icon_dir(dir))
            break
        }
    }
    Gtk.Window.set_default_icon_name(APP_ID)
    win.set_icon_name(APP_ID)
}

function badge(size) {
    local img = Gtk.Image.new_from_icon_name(APP_ID)
    img.set_pixel_size(size)
    return img
}

return {APP_ID = APP_ID, register_icon = register_icon, badge = badge}
