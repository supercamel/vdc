"""Status icon helper. Its only connection to GTK is a pair of lifetime-bound pipes."""
from pathlib import Path
import sys

ICON = Path(__file__).resolve().parent.parent / "images" / "org.vdc.client.png"
ACTIONS = {1: ("Show VDC", "show"), 2: ("Hide VDC", "hide"), 3: ("Quit VDC", "quit")}


def notify(action):
    print(action, flush=True)


def windows():
    from PIL import Image
    import pystray

    def menu_item(i):
        label, action = ACTIONS[i]
        return pystray.MenuItem(label, lambda: notify(action), default=i == 1)

    def setup(icon):
        icon.visible = True
        notify("ready")
        sys.stdin.buffer.read()
        icon.stop()

    with Image.open(ICON) as image:
        icon = pystray.Icon("VDC", image, "VDC", pystray.Menu(*(menu_item(i) for i in ACTIONS)))
        icon.run(setup)


def linux():
    import gi
    gi.require_version("GdkPixbuf", "2.0")
    from gi.repository import GdkPixbuf, Gio, GLib

    variant = GLib.Variant
    watcher = "org.kde.StatusNotifierWatcher"
    item = "org.kde.StatusNotifierItem"
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    loop = GLib.MainLoop()

    # StatusNotifier pixmaps are network-order ARGB. Supply the pixels directly
    # so neither the shell nor a sandbox needs to locate the checkout's icons.
    pixmaps = []
    for size in (22, 32, 48):
        pix = GdkPixbuf.Pixbuf.new_from_file_at_scale(str(ICON), size, size, True)
        rgba = pix.get_pixels()
        argb = bytearray(len(rgba))
        for channel in range(4):
            argb[channel::4] = rgba[(channel - 1) % 4::4]
        pixmaps.append((size, size, bytes(argb)))

    def export(path, interface, properties, methods, handler):
        xml = f'<node><interface name="{interface}">'
        for name, value in properties.items():
            xml += f'<property name="{name}" type="{value.get_type_string()}" access="read"/>'
        for name, (inputs, outputs) in methods.items():
            xml += f'<method name="{name}">'
            for direction, types in (("in", inputs), ("out", outputs)):
                for kind in types.split():
                    xml += f'<arg direction="{direction}" type="{kind}"/>'
            xml += '</method>'
        info = Gio.DBusNodeInfo.new_for_xml(xml + '</interface></node>')

        def call(conn, sender, path, interface, name, args, invocation):
            invocation.return_value(handler(name, args.unpack()))

        bus.register_object(path, info.interfaces[0], call,
                            lambda conn, sender, path, interface, name: properties.get(name), None)

    def activate(name, args):
        if name in ("Activate", "SecondaryActivate", "ContextMenu"):
            notify("show")

    export("/StatusNotifierItem", item, {
        "Category": variant("s", "Communications"), "Id": variant("s", "org.vdc.client"),
        "Title": variant("s", "VDC"), "Status": variant("s", "Active"),
        "WindowId": variant("i", 0), "Menu": variant("o", "/Menu"), "ItemIsMenu": variant("b", False),
        "IconName": variant("s", ""), "IconPixmap": variant("a(iiay)", pixmaps),
        "ToolTip": variant("(sa(iiay)ss)", ("", [], "VDC", "")),
    }, {"Activate": ("i i", ""), "SecondaryActivate": ("i i", ""), "ContextMenu": ("i i", ""),
        "Scroll": ("i s", "")}, activate)

    props = {0: {"children-display": variant("s", "submenu")}}
    for i, (label, _) in ACTIONS.items():
        props[i] = {"label": variant("s", label), "visible": variant("b", True), "enabled": variant("b", True)}

    def menu(name, args):
        if name == "GetLayout":
            root, depth, _ = args
            children = [variant("(ia{sv}av)", (i, props[i], [])) for i in ACTIONS] if root == 0 and depth else []
            return variant("(u(ia{sv}av))", (1, (root, props.get(root, {}), children)))
        if name == "GetGroupProperties":
            return variant("(a(ia{sv}))", ([(i, props[i]) for i in args[0] or props if i in props],))
        if name == "GetProperty":
            return variant("(v)", (props.get(args[0], {}).get(args[1], variant("s", "")),))
        if name == "AboutToShow":
            return variant("(b)", (False,))
        if name == "AboutToShowGroup":
            return variant("(aiai)", ([], []))
        for i, event, _, _ in ([args] if name == "Event" else args[0]):
            if event == "clicked" and i in ACTIONS:
                notify(ACTIONS[i][1])
        if name == "EventGroup":
            return variant("(ai)", ([],))

    export("/Menu", "com.canonical.dbusmenu", {
        "Version": variant("u", 4), "TextDirection": variant("s", "ltr"),
        "Status": variant("s", "normal"), "IconThemePath": variant("as", []),
    }, {"GetLayout": ("i i as", "u (ia{sv}av)"), "GetGroupProperties": ("ai as", "a(ia{sv})"),
        "GetProperty": ("i s", "v"), "Event": ("i s v u", ""), "EventGroup": ("a(isvu)", "ai"),
        "AboutToShow": ("i", "b"), "AboutToShowGroup": ("ai", "ai ai")}, menu)

    def register(conn, name, owner):
        try:
            conn.call_sync(owner, "/StatusNotifierWatcher", watcher, "RegisterStatusNotifierItem",
                           variant("(s)", ("/StatusNotifierItem",)), None, Gio.DBusCallFlags.NONE, 3000, None)
            host = conn.call_sync(owner, "/StatusNotifierWatcher", "org.freedesktop.DBus.Properties", "Get",
                                  variant("(ss)", (watcher, "IsStatusNotifierHostRegistered")), None,
                                  Gio.DBusCallFlags.NONE, 3000, None)
            notify("ready" if host.unpack()[0] else "unavailable")
        except GLib.Error:
            notify("unavailable")

    Gio.bus_watch_name_on_connection(bus, watcher, Gio.BusNameWatcherFlags.NONE, register,
                                     lambda *_: notify("unavailable"))
    def closed(*_):
        loop.quit()
        return False
    GLib.unix_fd_add_full(GLib.PRIORITY_DEFAULT, 0, GLib.IOCondition.HUP | GLib.IOCondition.ERR, closed)
    loop.run()


if __name__ == "__main__":
    try:
        windows() if sys.platform == "win32" else linux()
    except Exception as exc:
        print(f"[tray] Tray unavailable: {exc}", file=sys.stderr)
