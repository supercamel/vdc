// Native desktop integration for the SQGI tray process. One icon per process.
#include <gio/gio.h>
#include <stdlib.h>
static GQueue pending = G_QUEUE_INIT;
static void notify(const char *text) { g_queue_push_tail(&pending, g_strdup(text)); }
static const char *actions[] = {NULL, "show", "hide", "quit"};

#ifdef G_OS_WIN32
#include <windows.h>
#include <shellapi.h>
static NOTIFYICONDATAW item;
static UINT taskbar;
static void remove_icon(void) { Shell_NotifyIconW(NIM_DELETE, &item); }
static void add_icon(void) { notify(Shell_NotifyIconW(NIM_ADD, &item) ? "ready" : "unavailable"); }
static LRESULT CALLBACK handle(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == taskbar && taskbar) {
        add_icon();
        return 0;
    }
    if (msg != WM_APP + 1)
        return DefWindowProcW(window, msg, wp, lp);
    if (lp == WM_LBUTTONUP)
        notify("show");
    if (lp == WM_RBUTTONUP || lp == WM_CONTEXTMENU) {
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, 1, L"Show VDC");
        AppendMenuW(menu, MF_STRING, 2, L"Hide VDC");
        AppendMenuW(menu, MF_STRING, 3, L"Quit VDC");
        POINT pt;
        GetCursorPos(&pt);
        SetForegroundWindow(window);
        int id = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y, 0, window, NULL);
        if (id > 0 && id <= 3)
            notify(actions[id]);
        DestroyMenu(menu);
    }
    return 0;
}
void vdc_tray(const char *icon) {
    WNDCLASSW wc = {0};
    wc.lpfnWndProc = handle;
    wc.lpszClassName = L"VDC.Tray";
    wc.hInstance = GetModuleHandleW(NULL);
    if (!RegisterClassW(&wc)) {
        notify("unavailable");
        return;
    }
    item.cbSize = sizeof item;
    item.hWnd = CreateWindowW(wc.lpszClassName, L"VDC", 0, 0, 0, 0, 0, NULL, NULL, wc.hInstance, NULL);
    item.uID = 1;
    item.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    item.uCallbackMessage = WM_APP + 1;
    wcscpy(item.szTip, L"VDC");
    gunichar2 *path = g_utf8_to_utf16(icon, -1, NULL, NULL, NULL);
    item.hIcon = LoadImageW(NULL, (WCHAR *)path, IMAGE_ICON, 0, 0, LR_LOADFROMFILE | LR_DEFAULTSIZE);
    g_free(path);
    if (!item.hIcon || !item.hWnd) {
        notify("unavailable");
        return;
    }
    taskbar = RegisterWindowMessageW(L"TaskbarCreated");
    atexit(remove_icon);
    add_icon();
}
#else
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <string.h>
#define WATCHER "org.kde.StatusNotifierWatcher"
#define ITEM "org.kde.StatusNotifierItem"
#define MENU "com.canonical.dbusmenu"
#define IN(t) "<arg type='" t "' direction='in'/>"
#define OUT(t) "<arg type='" t "' direction='out'/>"
#define PROP(k, t) "<property name='" k "' type='" t "' access='read'/>"
#define METHOD(k, args) "<method name='" k "'>" args "</method>"
static const char xml[] = "<node><interface name='" ITEM "'>" PROP("Category", "s") PROP("Id", "s") PROP(
    "Title", "s") PROP("Status", "s") PROP("WindowId", "i") PROP("Menu", "o") PROP("ItemIsMenu", "b")
    PROP("IconName", "s") PROP("IconThemePath", "s") PROP("IconPixmap", "a(iiay)") PROP("ToolTip", "(sa(iiay)ss)")
        METHOD("Activate", IN("i") IN("i")) METHOD("SecondaryActivate", IN("i") IN("i"))
            METHOD("ContextMenu", IN("i") IN("i")) METHOD(
                "Scroll", IN("i") IN("s")) "</interface><interface name='" MENU "'>" PROP("Version", "u")
                PROP("TextDirection", "s") PROP("Status", "s") PROP("IconThemePath", "as")
                    METHOD("GetLayout", IN("i") IN("i") IN("as") OUT("u") OUT("(ia{sv}av)"))
                        METHOD("GetGroupProperties", IN("ai") IN("as") OUT("a(ia{sv})"))
                            METHOD("GetProperty", IN("i") IN("s") OUT("v"))
                                METHOD("Event", IN("i") IN("s") IN("v") IN("u"))
                                    METHOD("EventGroup", IN("a(isvu)") OUT("ai"))
                                        METHOD("AboutToShow", IN("i") OUT("b"))
                                            METHOD("AboutToShowGroup",
                                                   IN("ai") OUT("ai") OUT("ai")) "</interface></node>";
static GVariant *pixels;
static GVariant *property(GDBusConnection *bus, const char *sender, const char *path, const char *iface,
                          const char *name, GError **err, gpointer ctx) {
    (void)bus;
    (void)sender;
    (void)path;
    (void)err;
    if (!strcmp(name, "IconPixmap"))
        return g_variant_ref(pixels);
    if (!strcmp(name, "ToolTip"))
        return g_variant_new("(sa(iiay)ss)", "", NULL, "VDC", "");
    if (!strcmp(name, "Menu"))
        return g_variant_new_object_path("/Menu");
    if (!strcmp(name, "ItemIsMenu"))
        return g_variant_new_boolean(FALSE);
    if (!strcmp(name, "WindowId"))
        return g_variant_new_int32(0);
    if (!strcmp(name, "Version"))
        return g_variant_new_uint32(4);
    if (!strcmp(name, "IconThemePath"))
        return !strcmp(iface, ITEM) ? g_variant_new_string(ctx) : g_variant_new_strv(NULL, 0);
    if (!strcmp(name, "Status"))
        return g_variant_new_string(!strcmp(iface, ITEM) ? "Active" : "normal");
    if (!strcmp(name, "Category"))
        return g_variant_new_string("Communications");
    if (!strcmp(name, "Id") || !strcmp(name, "IconName"))
        return g_variant_new_string("org.vdc.client");
    if (!strcmp(name, "Title"))
        return g_variant_new_string("VDC");
    if (!strcmp(name, "TextDirection"))
        return g_variant_new_string("ltr");
    return g_variant_new_string("");
}
static GVariant *properties(int id) {
    const char *labels[] = {"", "Show VDC", "Hide VDC", "Quit VDC"};
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
    if (!id)
        g_variant_builder_add(&b, "{sv}", "children-display", g_variant_new_string("submenu"));
    if (id > 0 && id <= 3) {
        g_variant_builder_add(&b, "{sv}", "label", g_variant_new_string(labels[id]));
        g_variant_builder_add(&b, "{sv}", "visible", g_variant_new_boolean(TRUE));
        g_variant_builder_add(&b, "{sv}", "enabled", g_variant_new_boolean(TRUE));
    }
    return g_variant_builder_end(&b);
}
static void clicked(GVariant *args) {
    int id;
    const char *action;
    g_variant_get_child(args, 0, "i", &id);
    g_variant_get_child(args, 1, "&s", &action);
    if (id > 0 && id <= 3 && !strcmp(action, "clicked"))
        notify(actions[id]);
}
static void method(GDBusConnection *bus, const char *sender, const char *path, const char *iface,
                   const char *name, GVariant *args, GDBusMethodInvocation *call, gpointer ctx) {
    (void)bus;
    (void)sender;
    (void)path;
    (void)ctx;
    GVariant *reply = NULL;
    if (!strcmp(iface, ITEM)) {
        if (strcmp(name, "Scroll"))
            notify("show");
    } else if (!strcmp(name, "GetLayout")) {
        int root, depth;
        g_variant_get_child(args, 0, "i", &root);
        g_variant_get_child(args, 1, "i", &depth);
        GVariantBuilder children;
        g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
        if (!root && depth)
            for (int i = 1; i <= 3; i++)
                g_variant_builder_add(&children, "v",
                                      g_variant_new("(i@a{sv}av)", i, properties(i), NULL));
        reply = g_variant_new("(u(i@a{sv}av))", 1, root, properties(root), &children);
    } else if (!strcmp(name, "GetGroupProperties")) {
        GVariantBuilder b;
        g_variant_builder_init(&b, G_VARIANT_TYPE("a(ia{sv})"));
        for (int i = 0; i <= 3; i++)
            g_variant_builder_add(&b, "(i@a{sv})", i, properties(i));
        reply = g_variant_new("(a(ia{sv}))", &b);
    } else if (!strcmp(name, "GetProperty")) {
        int id;
        const char *key;
        g_variant_get(args, "(i&s)", &id, &key);
        GVariant *dict = g_variant_ref_sink(properties(id)),
                 *value = g_variant_lookup_value(dict, key, NULL);
        reply = g_variant_new("(v)", value ? value : g_variant_new_string(""));
        if (value)
            g_variant_unref(value);
        g_variant_unref(dict);
    } else if (!strcmp(name, "Event"))
        clicked(args);
    else if (!strcmp(name, "EventGroup")) {
        GVariant *group = g_variant_get_child_value(args, 0);
        for (gsize i = 0; i < g_variant_n_children(group); i++) {
            GVariant *child = g_variant_get_child_value(group, i);
            clicked(child);
            g_variant_unref(child);
        }
        g_variant_unref(group);
        reply = g_variant_new("(ai)", NULL);
    } else if (!strcmp(name, "AboutToShow"))
        reply = g_variant_new("(b)", FALSE);
    else
        reply = g_variant_new("(aiai)", NULL, NULL);
    g_dbus_method_invocation_return_value(call, reply);
}
static void appeared(GDBusConnection *bus, const char *name, const char *owner, gpointer data) {
    (void)name;
    (void)data;
    GVariant *reply = g_dbus_connection_call_sync(
        bus, owner, "/StatusNotifierWatcher", WATCHER, "RegisterStatusNotifierItem",
        g_variant_new("(s)", "/StatusNotifierItem"), NULL, 0, 3000, NULL, NULL);
    if (!reply) {
        notify("unavailable");
        return;
    }
    g_variant_unref(reply);
    reply = g_dbus_connection_call_sync(bus, owner, "/StatusNotifierWatcher",
                                        "org.freedesktop.DBus.Properties", "Get",
                                        g_variant_new("(ss)", WATCHER, "IsStatusNotifierHostRegistered"),
                                        G_VARIANT_TYPE("(v)"), 0, 3000, NULL, NULL);
    gboolean ready = FALSE;
    if (reply) {
        GVariant *host;
        g_variant_get(reply, "(v)", &host);
        ready = g_variant_is_of_type(host, G_VARIANT_TYPE_BOOLEAN) && g_variant_get_boolean(host);
        g_variant_unref(host);
        g_variant_unref(reply);
    }
    notify(ready ? "ready" : "unavailable");
}
static void vanished(GDBusConnection *bus, const char *name, gpointer data) {
    (void)bus;
    (void)name;
    (void)data;
    notify("unavailable");
}
void vdc_tray(const char *icon) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) {
        notify("unavailable");
        return;
    }
    GVariantBuilder images;
    g_variant_builder_init(&images, G_VARIANT_TYPE("a(iiay)"));
    const int sizes[] = {22, 32, 48};
    for (int i = 0; i < 3; i++) {
        int n = sizes[i];
        GdkPixbuf *pix = gdk_pixbuf_new_from_file_at_scale(icon, n, n, FALSE, NULL);
        if (!pix || !gdk_pixbuf_get_has_alpha(pix)) {
            notify("unavailable");
            return;
        }
        guint8 *argb = g_malloc(n * n * 4);
        for (int y = 0; y < n; y++)
            for (int x = 0; x < n; x++) {
                guint8 *src = gdk_pixbuf_get_pixels(pix) + y * gdk_pixbuf_get_rowstride(pix) + x * 4;
                guint8 *dst = argb + 4 * (y * n + x);
                dst[0] = src[3];
                memcpy(dst + 1, src, 3);
            }
        g_variant_builder_add(&images, "(ii@ay)", n, n,
                              g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, argb, n * n * 4, 1));
        g_free(argb);
        g_object_unref(pix);
    }
    pixels = g_variant_ref_sink(g_variant_builder_end(&images));
    static const GDBusInterfaceVTable table = {.method_call = method, .get_property = property};
    GDBusNodeInfo *info = g_dbus_node_info_new_for_xml(xml, NULL);
    if (!info ||
        !g_dbus_connection_register_object(bus, "/StatusNotifierItem", info->interfaces[0], &table,
                                           g_path_get_dirname(icon), g_free, NULL) ||
        !g_dbus_connection_register_object(bus, "/Menu", info->interfaces[1], &table, NULL, NULL,
                                           NULL)) {
        notify("unavailable");
        return;
    }
    g_bus_watch_name_on_connection(bus, WATCHER, 0, appeared, vanished, NULL, NULL);
}
#endif
char *vdc_tray_event(void) {
#ifdef G_OS_WIN32
    MSG msg;
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
#endif
    return g_queue_pop_head(&pending);
}
