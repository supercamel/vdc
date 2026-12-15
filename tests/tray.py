"""Run in a private bus with a simulated GNOME indicator host."""
from pathlib import Path
import os
import subprocess
import sys
from gi.repository import Gio, GLib

if __name__ == "__main__" and "--private" not in sys.argv:
    os.execvp("dbus-run-session", ["dbus-run-session", "--", sys.executable, "-B", __file__, "--private"])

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
proc = subprocess.Popen([sys.executable, "-B", Path(__file__).resolve().parents[1] / "native/tray.py"],
                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def expect(line):
    import select
    assert select.select([proc.stdout], [], [], 4)[0]
    assert proc.stdout.readline().strip() == line, line
try:
    GLib.timeout_add_seconds(5, loop.quit)
    loop.run()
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
    assert all(w*h*4 == len(data) for w,h,data in props["IconPixmap"])
    call(path, item, "Activate", GLib.Variant("(ii)", (0,0)))
    expect("show")
    menu = "com.canonical.dbusmenu"
    revision, (_, _, rows) = call(props["Menu"], menu, "GetLayout", GLib.Variant("(iias)", (0,-1,[])))
    assert [label["label"] for _,label,_ in rows] == ["Show VDC", "Hide VDC", "Quit VDC"]
    for i, label, _ in rows:
        call(props["Menu"], menu, "Event", GLib.Variant("(isvu)", (i,"clicked",GLib.Variant("i",0),0)))
        expect(label["label"].split()[0].lower())
    Gio.bus_unown_name(owner)
    expect("unavailable")
    print("Private tray registration, pixmaps, menu actions and host loss passed")
finally:
    proc.stdin.close()
    assert proc.wait(timeout=4) == 0
