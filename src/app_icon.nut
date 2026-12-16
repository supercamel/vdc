local GLib = import("GLib")
local Gtk = import("Gtk", "4.0")
local APP_ID = "org.vdc.client"

function write_if_changed(path, data) {
    if (GLib.file_test(path, GLib.FileTest.is_regular) && GLib.file_get_contents(path) == data)
        return
    if (!GLib.file_set_contents(path, data, data.len())) throw "Cannot write " + path
}

// The shell cannot see the AppImage's private icon theme and AppRun is
// only valid inside the mount. Keep the desktop ID and WM class from the build.
function install_appimage_entry() {
    local image = GLib.getenv("APPIMAGE")
    local root = GLib.getenv("SQGI_APPDIR")
    if (!image || !root || !GLib.path_is_absolute(image) || !GLib.path_is_absolute(root)) return

    local data = GLib.get_user_data_dir()
    local apps = GLib.build_filenamev([data, "applications"])
    local icons = GLib.build_filenamev([data, "icons", "hicolor", "256x256", "apps"])
    local desktop = GLib.build_filenamev([apps, APP_ID + ".desktop"])
    local icon = GLib.build_filenamev([icons, APP_ID + ".png"])
    local group = "Desktop Entry"
    local marker = "X-VDC-AppImage"
    try {
        // Leave launchers managed by the user or another installer alone.
        if (GLib.file_test(desktop, GLib.FileTest.is_symlink) ||
            GLib.file_test(icon, GLib.FileTest.is_symlink)) return
        if (GLib.file_test(desktop, GLib.FileTest.exists)) {
            local existing = GLib.KeyFile.new()
            existing.load_from_file(desktop, GLib.KeyFileFlags.none)
            try {
                if (!existing.get_boolean(group, marker)) return
            } catch (_) { return }
        }

        local entry = GLib.KeyFile.new()
        entry.load_from_file(GLib.build_filenamev([root, APP_ID + ".desktop"]), GLib.KeyFileFlags.none)
        // Exec has its own quoting and field codes. KeyFile handles the outer escaping.
        local command = image.replace("\\", "\\\\").replace("\"", "\\\"")
            .replace("$", "\\$").replace("`", "\\`").replace("%", "%%")
        // GIO checks the first word before expanding %% in an AppImage filename.
        entry.set_string(group, "Exec", "env \"" + command + "\"")
        entry.set_string(group, "TryExec", image)
        entry.set_string(group, "Icon", icon)
        entry.set_boolean(group, marker, true)
        if (GLib.mkdir_with_parents(apps, 493) != 0 || GLib.mkdir_with_parents(icons, 493) != 0)
            throw "Cannot create the desktop integration directories"
        local png = GLib.file_get_contents(GLib.build_filenamev([root, APP_ID + ".png"]))
        write_if_changed(icon, png)
        write_if_changed(desktop, entry.to_data())
    } catch (e) {
        print("[icon] Could not install the AppImage launcher. " + e + "\n")
    }
}

// GTK periodically checks every theme under every search path on the UI
// thread. Keep those lookups local even when the checkout is on a share.
function local_icon_dir(dir) {
    local name = APP_ID + ".png"
    local cache = GLib.build_filenamev([GLib.get_user_cache_dir(), "pisschord", "icons"])
    local target = GLib.build_filenamev([cache, name])
    try {
        if (GLib.mkdir_with_parents(cache, 448) != 0) return dir
        local image = GLib.file_get_contents(GLib.build_filenamev([dir, name]))
        write_if_changed(target, image)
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

return {APP_ID = APP_ID, install_appimage_entry = install_appimage_entry,
        register_icon = register_icon, badge = badge}
