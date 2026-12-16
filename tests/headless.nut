// Run the GTK fixtures on a private Weston display, even from a desktop shell.
local Gio = import("Gio")
local GLib = import("GLib")
local runtime = GLib.dir_make_tmp("vdc-gtk-XXXXXX")
local socket = "wayland-test"
local launcher = Gio.SubprocessLauncher.new(Gio.SubprocessFlags.none)
foreach (key in ["DISPLAY", "WAYLAND_SOCKET", "WAYLAND_DISPLAY", "WAYLAND_SERVER_SOCKET"]) {
    launcher.unsetenv(key)
}
launcher.setenv("XDG_RUNTIME_DIR", runtime, true)
launcher.setenv("DBUS_SESSION_BUS_ADDRESS", "disabled:", true)
launcher.setenv("GTK_A11Y", "none", true)
launcher.setenv("GDK_BACKEND", "wayland", true)
launcher.setenv("GSK_RENDERER", "cairo", true)

local weston = null
local failure = null
try {
    weston = launcher.spawnv(["weston", "--backend=headless", "--no-config",
        "--shell=kiosk-shell.so", "--socket=" + socket, "--width=1440", "--height=900",
        "--idle-time=0", "--log=" + runtime + "/weston.log"])
    local path = runtime + "/" + socket
    for (local i = 0; i < 200 && !GLib.file_test(path, GLib.FileTest.exists); i++) GLib.usleep(10000)
    if (!GLib.file_test(path, GLib.FileTest.exists)) throw "Weston did not start"
    launcher.setenv("WAYLAND_DISPLAY", socket, true)
    launcher.spawnv(["sqgi", GLib.path_get_dirname(__FILE__) + "/login.nut"]).wait_check(null)
    launcher.spawnv(["sqgi", GLib.path_get_dirname(__FILE__) + "/layout.nut"]).wait_check(null)
    launcher.spawnv(["sqgi", GLib.path_get_dirname(__FILE__) + "/reactions.nut"]).wait_check(null)
    launcher.spawnv(["sqgi", GLib.path_get_dirname(__FILE__) + "/retention.nut"]).wait_check(null)
    launcher.spawnv(["sqgi", GLib.path_get_dirname(__FILE__) + "/translation.nut"]).wait_check(null)
    launcher.spawnv(["sqgi", GLib.path_get_dirname(__FILE__) + "/background.nut"]).wait_check(null)
    launcher.spawnv(["sqgi", GLib.path_get_dirname(__FILE__) + "/gtk.nut"]).wait_check(null)
} catch (e) {
    failure = e
}
if (weston != null) {
    weston.send_signal(15)
    weston.wait(null)
}
if (failure != null && GLib.file_test(runtime + "/weston.log", GLib.FileTest.exists)) {
    print(GLib.file_get_contents(runtime + "/weston.log"))
}
foreach (file in [socket, socket + ".lock", "weston.log"]) GLib.unlink(runtime + "/" + file)
GLib.rmdir(runtime)
if (failure != null) throw failure
