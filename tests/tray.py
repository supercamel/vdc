"""Exercise the tray worker or a complete Linux AppImage on a private bus."""
import argparse
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
from gi.repository import Gio, GLib

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--private", action="store_true", help=argparse.SUPPRESS)
parser.add_argument("--appimage", type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
if not args.private:
    command = ["dbus-run-session", "--", sys.executable, "-B", str(Path(__file__).resolve()), "--private"]
    if not args.appimage:
        os.execvp(command[0], command)
    # Exercise Exec quoting in a clean profile outside the checkout.
    with tempfile.TemporaryDirectory() as home:
        image = Path(home) / "VDC 100% (1).AppImage"
        shutil.copy(args.appimage, image)
        env = dict(os.environ, HOME=home, TMPDIR=home, XDG_DATA_HOME=home + "/data", XDG_CACHE_HOME=home + "/cache",
                   XDG_CONFIG_HOME=home + "/config", XDG_RUNTIME_DIR=home, GDK_BACKEND="x11",
                   GSK_RENDERER="cairo", GTK_A11Y="none", APPIMAGE_EXTRACT_AND_RUN="1")
        for key in ("VDC_DEV", "PISSCHORD_DEV", "VDC_NATIVE_DIR", "GI_TYPELIB_PATH", "LD_LIBRARY_PATH"):
            env.pop(key, None)
        sys.exit(subprocess.call(["xvfb-run", "-a", *command, "--appimage", image], cwd=home, env=env))

name = "org.kde.StatusNotifierWatcher"
bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
loop = GLib.MainLoop()
registered = []
def register(conn, sender, path, interface, method, params, invocation):
    registered.append((sender, params.unpack()[0]))
    invocation.return_value(None)
    loop.quit()

info = Gio.DBusNodeInfo.new_for_xml(f"""<node><interface name="{name}">
    <method name="RegisterStatusNotifierItem"><arg type="s" direction="in"/></method>
    <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
    </interface></node>""")
bus.register_object("/StatusNotifierWatcher", info.interfaces[0], register,
                    lambda *_: GLib.Variant("b", True), None)
owner = Gio.bus_own_name_on_connection(bus, name, Gio.BusNameOwnerFlags.NONE, None, None)
if args.appimage:
    proc = subprocess.Popen([args.appimage])
else:
    proc = subprocess.Popen(["sqgi", root / "src/workers/tray.nut"],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def expect(line):
    # The full application consumes worker messages itself.
    if args.appimage:
        return
    import select
    assert select.select([proc.stdout], [], [], 4)[0]
    assert proc.stdout.readline().strip() == line, line
try:
    GLib.timeout_add_seconds(30 if args.appimage else 5, loop.quit)
    loop.run()
    assert len(registered) == 1, "Tray failed to register"
    sender, path = registered[0]
    # The helper checks the host property before allowing close-to-tray.
    GLib.timeout_add(300, loop.quit)
    loop.run()
    expect("ready")
    def call(path, interface, method, args):
        return bus.call_sync(sender, path, interface, method, args, None, Gio.DBusCallFlags.NONE, 3000, None).unpack()
    item = "org.kde.StatusNotifierItem"
    props, = call(path, "org.freedesktop.DBus.Properties", "GetAll", GLib.Variant("(s)", (item,)))
    assert props["Title"] == "VDC" and props["Id"] == "org.vdc.client"
    assert props["IconName"] == props["Id"]
    icon_name = props["IconName"] + ".png"
    png = (root / "images" / icon_name).read_bytes()
    assert (Path(props["IconThemePath"]) / icon_name).read_bytes() == png
    assert props["IconPixmap"] and all(w*h*4 == len(data) for w,h,data in props["IconPixmap"])
    if args.appimage:
        data = Path(GLib.get_user_data_dir())
        entry = Gio.DesktopAppInfo.new("org.vdc.client.desktop")
        assert entry and entry.get_startup_wm_class() == props["Id"]
        assert Path(entry.get_filename()) == data / "applications/org.vdc.client.desktop"
        icon = Path(entry.get_string("Icon"))
        assert icon == data / "icons/hicolor/256x256/apps" / icon_name
        assert icon.read_bytes() == png
        assert entry.get_string("TryExec") == str(args.appimage)
        _, argv = GLib.shell_parse_argv(entry.get_commandline())
        assert argv[-1] == str(args.appimage).replace("%", "%%")
    call(path, item, "Activate", GLib.Variant("(ii)", (0,0)))
    expect("show")
    menu = "com.canonical.dbusmenu"
    revision, (_, _, rows) = call(props["Menu"], menu, "GetLayout", GLib.Variant("(iias)", (0,-1,[])))
    assert [label["label"] for _,label,_ in rows] == ["Show VDC", "Hide VDC", "Quit VDC"]
    for i, label, _ in rows:
        call(props["Menu"], menu, "Event", GLib.Variant("(isvu)", (i,"clicked",GLib.Variant("i",0),0)))
        expect(label["label"].split()[0].lower())
    if args.appimage:
        proc.wait(timeout=10)
        assert proc.returncode == 0
        print("AppImage launcher, tray icon, menu and shutdown passed")
    else:
        Gio.bus_unown_name(owner)
        expect("unavailable")
        print("Private tray registration, pixmaps, menu actions and host loss passed")
finally:
    if proc.stdin:
        proc.stdin.close()
        assert proc.wait(timeout=4) == 0
    elif proc.poll() is None:
        proc.terminate()
        proc.wait(timeout=4)
