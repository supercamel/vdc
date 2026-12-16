// src/theme.nut — Libadwaita (Adw 1) + Curated Gradience Community Themes (themes/*.json)

local Gtk  = import("Gtk", "4.0")
local Gdk  = import("Gdk", "4.0")
local Adw  = import("Adw", "1")
local Gio  = import("Gio")
local GLib = import("GLib")

local THEMES = [
    { id = "catppuccin-frappe", label = "Catppuccin Frappé", dark = true,  file = "themes/catppuccin-frappe.json" },
    { id = "dracula-dark",      label = "Dracula Dark",      dark = true,  file = "themes/dracula-dark.json" },
    { id = "nord-dark",         label = "Nord Dark",         dark = true,  file = "themes/nord-dark.json" },
    { id = "adwaita-black",     label = "Adwaita Black",     dark = true,  file = "themes/adwaita-black.json" },
    { id = "adwaita-dark",      label = "Adwaita Dark",      dark = true,  file = null },
    { id = "catppuccin-latte",  label = "Catppuccin Latte",  dark = false, file = "themes/catppuccin-latte.json" },
    { id = "adwaita-light",     label = "Adwaita Light",     dark = false, file = null },
]

// Minimal structural CSS that defers all widget chrome to Libadwaita's native stylesheet
local LAYOUT_CSS =
    ".gif-preview { background: alpha(@window_fg_color, 0.07); border-radius: 8px; }\n" +
    ".gif-tile { border: 0; padding: 0; background: transparent; border-radius: 8px; box-shadow: none; }\n" +
    ".gif-tile:hover { outline: 2px solid @accent_bg_color; outline-offset: -2px; }\n" +
    ".gif-star { background: rgba(20,20,25,0.82); color: #ffd35c; border-radius: 16px; min-width: 24px; min-height: 24px; font-size: 16px; padding: 1px; margin: 4px; }\n" +
    ".image-viewer { background-color: #09090b; border: none; padding: 0; }\n" +
    ".image-tools { background-color: rgba(24,24,29,0.92); color: white; border-radius: 12px; padding: 6px; }\n" +
    ".image-tools button { color: white; border-radius: 8px; }\n" +
    ".image-tools button:hover { background-color: rgba(255,255,255,0.14); }\n" +
    ".guild-rail { background-color: @headerbar_bg_color; border-right: 1px solid alpha(@window_fg_color, 0.08); padding: 8px 0px; }\n" +
    ".server-icon-preview { background-color: alpha(@window_fg_color, 0.10); border-radius: 38px; font-weight: 700; font-size: 19px; }\n" +
    ".guild-btn { min-width: 44px; min-height: 44px; border-radius: 22px; padding: 0; font-weight: 700; font-size: 13px; background-color: alpha(@window_fg_color, 0.08); background-image: none; box-shadow: none; border: none; }\n" +
    ".guild-btn:hover { border-radius: 14px; background-color: @accent_bg_color; color: @accent_fg_color; }\n" +
    ".guild-btn.active { border-radius: 14px; background-color: @accent_bg_color; color: @accent_fg_color; }\n" +
    ".server-option { padding: 6px 8px; min-height: 22px; border-radius: 5px; font-weight: 400; }\n" +
    ".server-option.server-danger { color: @destructive_color; }\n" +
    ".guild-pill { min-width: 4px; border-radius: 0 4px 4px 0; background-color: transparent; margin-right: 4px; }\n" +
    ".guild-pill.unread { min-height: 10px; background-color: @window_fg_color; }\n" +
    ".guild-pill.active { min-height: 32px; background-color: @accent_bg_color; }\n" +
    ".rail-sep { background-color: alpha(@window_fg_color, 0.12); min-height: 1px; margin: 4px 16px; }\n" +
    ".badge-mention { background-color: @destructive_bg_color; color: @destructive_fg_color; font-size: 10px; font-weight: 800; border-radius: 99px; padding: 1px 6px; }\n" +

    ".channel-sidebar { background-color: @window_bg_color; border-right: 1px solid alpha(@window_fg_color, 0.08); }\n" +
    ".guild-header { background-color: @headerbar_bg_color; border-bottom: 1px solid alpha(@window_fg_color, 0.08); padding: 10px 14px; min-height: 48px; }\n" +
    ".guild-title { font-weight: 700; font-size: 15px; }\n" +
    ".category-btn { background: transparent; background-image: none; box-shadow: none; border: none; opacity: 0.72; font-size: 11px; font-weight: 700; padding: 10px 10px 4px 10px; }\n" +
    ".category-drop { background-color: alpha(@accent_bg_color, 0.24); border-radius: 6px; }\n" +
    ".category-btn:hover { opacity: 1.0; }\n" +
    ".channel-row { background: transparent; background-image: none; box-shadow: none; border: none; border-radius: 6px; padding: 6px 10px; margin: 1px 8px; opacity: 0.80; }\n" +
    ".channel-row:hover { background-color: alpha(@window_fg_color, 0.08); opacity: 1.0; }\n" +
    ".channel-row.active { background-color: alpha(@accent_bg_color, 0.22); opacity: 1.0; font-weight: 600; }\n" +
    ".channel-row.unread { opacity: 1.0; font-weight: 700; }\n" +
    ".channel-row.member-danger { color: @destructive_color; }\n" +
    ".channel-row.member-danger:hover { color: @destructive_fg_color; background-color: @destructive_bg_color; }\n" +
    ".voice-member-row { padding: 2px 12px 2px 32px; opacity: 0.78; font-size: 12px; }\n" +

    ".user-panel { background-color: @headerbar_bg_color; border-top: 1px solid alpha(@window_fg_color, 0.08); padding: 6px 8px; }\n" +
    ".user-panel-name { font-weight: 600; font-size: 13px; }\n" +
    ".user-panel-sub { font-size: 11px; opacity: 0.70; }\n" +
    ".icon-btn { background: transparent; background-image: none; box-shadow: none; border: none; border-radius: 6px; padding: 6px 8px; }\n" +
    ".icon-btn:hover { background-color: alpha(@window_fg_color, 0.09); }\n" +
    ".icon-btn.active { background-color: alpha(@accent_bg_color, 0.22); }\n" +

    ".chat-area { background-color: @view_bg_color; }\n" +
    ".background-preview { background-color: @view_bg_color; border-radius: 10px; }\n" +
    ".texture-dots { background-image: radial-gradient(circle, @window_fg_color 1px, transparent 1.5px); background-size: 18px 18px; }\n" +
    ".texture-grid { background-image: linear-gradient(@window_fg_color 1px, transparent 1px), linear-gradient(to right, @window_fg_color 1px, transparent 1px); background-size: 28px 28px; }\n" +
    ".texture-diagonal { background-image: repeating-linear-gradient(135deg, @window_fg_color 0, @window_fg_color 1px, transparent 1px, transparent 10px); }\n" +
    ".texture-weave { background-image: linear-gradient(45deg, transparent 45%, @window_fg_color 45%, @window_fg_color 55%, transparent 55%), linear-gradient(-45deg, transparent 45%, @window_fg_color 45%, @window_fg_color 55%, transparent 55%); background-size: 12px 12px; }\n" +
    ".chat-header { background-color: @headerbar_bg_color; border-bottom: 1px solid alpha(@window_fg_color, 0.08); padding: 8px 16px; min-height: 48px; }\n" +
    ".chat-header-title { font-weight: 700; font-size: 15px; }\n" +
    ".chat-header-topic { font-size: 12px; opacity: 0.72; }\n" +

    ".date-divider-line { background-color: alpha(@window_fg_color, 0.12); min-height: 1px; }\n" +
    ".date-divider-label { font-size: 11px; font-weight: 700; opacity: 0.65; padding: 0 8px; }\n" +

    ".msg-row { padding: 3px 16px; border-radius: 6px; }\n" +
    ".msg-row.grouped { padding-top: 1px; padding-bottom: 1px; }\n" +
    ".msg-row.first-in-group { margin-top: 10px; }\n" +
    ".msg-row:hover { background-color: alpha(@window_fg_color, 0.04); }\n" +
    ".msg-row.mentioned { background-color: alpha(@warning_bg_color, 0.12); border-left: 3px solid @warning_bg_color; }\n" +
    ".msg-author { font-weight: 700; font-size: 14px; }\n" +
    ".msg-bot-tag { background-color: @accent_bg_color; color: @accent_fg_color; font-size: 9px; font-weight: 800; border-radius: 4px; padding: 1px 5px; }\n" +
    ".msg-time { font-size: 11px; opacity: 0.62; }\n" +
    ".msg-body { font-size: 14px; }\n" +
    "textview.inline-emoji, textview.inline-emoji text { background-color: transparent; color: inherit; }\n" +
    ".msg-reply-ref { font-size: 12px; opacity: 0.72; margin-bottom: 2px; }\n" +
    ".msg-actions { background-color: @popover_bg_color; border: 1px solid alpha(@window_fg_color, 0.12); border-radius: 8px; padding: 2px; box-shadow: 0 2px 8px rgba(0, 0, 0, 0.25); }\n" +
    ".msg-action-btn { background: transparent; background-image: none; box-shadow: none; border: none; border-radius: 6px; padding: 3px 7px; font-size: 12px; }\n" +
    ".msg-action-btn:hover { background-color: alpha(@window_fg_color, 0.10); }\n" +
    ".msg-action-btn.danger:hover { background-color: @destructive_bg_color; color: @destructive_fg_color; }\n" +
    ".translation-bar { margin: 3px 0; padding: 3px 8px; border-left: 2px solid @accent_bg_color; background: alpha(@window_fg_color,0.04); border-radius: 0 7px 7px 0; }\n" +
    ".translation-bar button { font-size: 12px; min-height: 22px; min-width: 16px; padding: 2px 6px; }\n" +
    ".translation-bar button.flat { color: @accent_color; }\n" +

    ".embed-card { background-color: @card_bg_color; border: 1px solid alpha(@window_fg_color, 0.08); border-radius: 8px; border-left: 4px solid @accent_bg_color; padding: 10px 12px; margin-top: 4px; }\n" +
    ".embed-title { font-weight: 700; font-size: 14px; }\n" +
    ".embed-desc { font-size: 13px; }\n" +
    ".embed-field-name { font-weight: 700; font-size: 12px; }\n" +
    ".embed-field-val { font-size: 12px; }\n" +
    ".embed-footer { font-size: 11px; opacity: 0.68; }\n" +

    ".attach-card { background-color: @card_bg_color; border: 1px solid alpha(@window_fg_color, 0.10); border-radius: 8px; padding: 8px 12px; margin-top: 4px; }\n" +
    ".reaction-pill { background-color: alpha(@window_fg_color, 0.06); background-image: none; box-shadow: none; border: 1px solid alpha(@window_fg_color, 0.10); border-radius: 8px; padding: 2px 8px; font-size: 12px; }\n" +
    ".reaction-pill:hover { border-color: alpha(@window_fg_color, 0.30); }\n" +
    ".reaction-pill.reacted { background-color: alpha(@accent_bg_color, 0.22); border-color: @accent_bg_color; }\n" +

    ".composer-wrap { padding: 0 16px 14px 16px; }\n" +
    ".composer-banner { background-color: @card_bg_color; border: 1px solid alpha(@window_fg_color, 0.08); border-bottom: none; border-radius: 8px 8px 0 0; padding: 6px 12px; font-size: 12px; opacity: 0.85; }\n" +
    ".composer-box { background-color: @card_bg_color; border: 1px solid alpha(@window_fg_color, 0.12); border-radius: 10px; padding: 4px 8px; }\n" +
    ".composer-textview { background-color: transparent; font-size: 14px; }\n" +
    ".composer-textview text { background-color: transparent; }\n" +
    ".typing-bar { padding: 2px 18px 4px 18px; font-size: 12px; opacity: 0.72; min-height: 20px; }\n" +

    ".primary-btn { background-color: @accent_bg_color; color: @accent_fg_color; background-image: none; border: none; border-radius: 8px; font-weight: 600; padding: 6px 14px; }\n" +
    ".primary-btn:hover { filter: brightness(1.08); }\n" +
    ".danger-btn { background-color: @destructive_bg_color; color: @destructive_fg_color; background-image: none; border: none; border-radius: 8px; font-weight: 600; padding: 6px 14px; }\n" +
    ".secondary-btn { background-color: alpha(@window_fg_color, 0.10); background-image: none; box-shadow: none; border: none; border-radius: 8px; font-weight: 600; padding: 6px 14px; }\n" +
    ".secondary-btn:hover { background-color: alpha(@window_fg_color, 0.16); }\n" +

    ".member-sidebar { background-color: @window_bg_color; border-left: 1px solid alpha(@window_fg_color, 0.08); padding: 8px 6px; }\n" +
    ".member-group-title { font-size: 11px; font-weight: 700; opacity: 0.65; padding: 12px 8px 4px 8px; }\n" +
    ".member-row { background: transparent; background-image: none; box-shadow: none; border: none; border-radius: 6px; padding: 5px 8px; }\n" +
    ".member-row:hover { background-color: alpha(@window_fg_color, 0.08); }\n" +
    ".avatar-circle { border-radius: 999px; font-weight: 700; color: #ffffff; }\n" +
    ".av-bg-0 { background-color: #5865f2; }\n" +
    ".av-bg-1 { background-color: #3ba55c; }\n" +
    ".av-bg-2 { background-color: #faa61a; }\n" +
    ".av-bg-3 { background-color: #ed4245; }\n" +
    ".av-bg-4 { background-color: #eb459e; }\n" +
    ".av-bg-5 { background-color: #9b59b6; }\n" +
    ".av-bg-6 { background-color: #1abc9c; }\n" +
    ".av-bg-7 { background-color: #e67e22; }\n" +
    ".av-bg-8 { background-color: #3498db; }\n" +
    ".av-bg-9 { background-color: #e91e63; }\n" +
    ".av-img { border-radius: 999px; }\n" +
    ".status-dot { min-width: 10px; min-height: 10px; border-radius: 5px; border: 2px solid @window_bg_color; }\n" +
    ".status-online { background-color: @success_bg_color; }\n" +
    ".status-idle { background-color: @warning_bg_color; }\n" +
    ".status-dnd { background-color: @destructive_bg_color; }\n" +
    ".status-offline { background-color: alpha(@window_fg_color, 0.40); }\n" +

    ".search-drawer { background-color: @window_bg_color; border-left: 1px solid alpha(@window_fg_color, 0.08); padding: 10px; }\n" +
    ".search-result-card { background-color: @card_bg_color; border: 1px solid alpha(@window_fg_color, 0.08); border-radius: 8px; padding: 8px 10px; margin-bottom: 6px; }\n" +
    ".login-card { background-color: @card_bg_color; border-radius: 12px; padding: 24px 28px; border: 1px solid alpha(@window_fg_color, 0.10); }\n" +
    ".status-banner { background-color: @accent_bg_color; color: @accent_fg_color; padding: 4px 12px; font-size: 12px; font-weight: 600; }\n" +
    ".status-banner.error { background-color: @destructive_bg_color; color: @destructive_fg_color; }\n" +
    ".status-banner.demo { background-color: @headerbar_bg_color; color: @headerbar_fg_color; border-bottom: 1px solid alpha(@window_fg_color, 0.08); }\n"

// Keep the selected theme’s surfaces. Use the icon colours for VDC controls.
local VDC_CSS = @"
.vdc-wordmark { font-size: 30px; font-weight: 900; letter-spacing: 2px; }
.login-card .primary-btn { background: #ffe735; color: #201535; font-weight: 800; }
.login-card .primary-btn:hover { background: #ffef77; }
.vdc { background: @window_bg_color; }
.vdc .guild-rail {
    background: @window_bg_color; padding: 7px 14px 5px 14px;
    border: none; border-bottom: 1px solid alpha(@window_fg_color,0.1);
}
.vdc .guild-btn { border-radius: 15px; font-weight: 800; }
.vdc .dock-color-0 { background: #a6e3c2; color: #14352e; }
.vdc .dock-color-1 { background: #c7bcf9; color: #322355; }
.vdc .dock-color-2 { background: #f3b3bb; color: #51232f; }
.vdc .dock-color-3 { background: #a5cff4; color: #193551; }
.vdc .dock-color-4 { background: #f7c59a; color: #52301d; }
.vdc .guild-btn:hover { border-radius: 10px; filter: brightness(1.08); }
.vdc .guild-btn.active { border-radius: 12px; background: #ffe735; color: #292311; }
.vdc .guild-pill { margin: 4px 0 0 0; min-height: 3px; min-width: 8px; border-radius: 3px; }
.vdc .guild-pill.active { background-color: #9064ff; min-width: 26px; }
.vdc .guild-btn.dock-home { background: transparent; padding: 0 16px 0 5px; color: @window_fg_color; }
.vdc .guild-btn.dock-home:hover, .vdc .guild-btn.dock-home.active { background: alpha(@window_fg_color,0.08); }
.dock-title { font-size: 18px; font-weight: 900; letter-spacing: 1px; }
.dock-subtitle { font-size: 11px; opacity: 0.7; font-weight: 500; }
.dock-jump { border-radius: 12px; font-size: 13px; padding: 6px 10px; font-weight: 500; }
.dock-key { font-size: 11px; font-weight: 600; border: 1px solid alpha(@window_fg_color,0.18); padding: 2px 5px; border-radius: 5px; }
.vdc .dock-arrow { min-width: 18px; padding: 5px 2px; }
.vdc .dock-arrow:disabled { opacity: 0; }
.vdc .channel-sidebar { min-width: 268px; border: none; }
.layout-tabs { margin: 12px 12px 6px; padding: 4px; background: alpha(@window_fg_color,0.06); border-radius: 12px; }
.layout-tabs button, .inbox-entry { background: transparent; box-shadow: none; border: none; border-radius: 8px; }
.layout-tabs button { padding: 6px 9px; min-height: 20px; font-size: 12px; font-weight: 650; }
.layout-tabs button:hover, .inbox-entry:hover { background: alpha(@window_fg_color,0.09); }
.layout-tabs button.selected { background: #ffe735; color: #272110; font-weight: 700; }
.inbox-entry { margin: 0 10px; padding: 7px 10px; font-weight: 400; }
.inbox-kind, .inbox-icon { font-size: 11px; font-weight: 800; min-width: 32px; min-height: 32px; border-radius: 10px; }
.vdc .inbox-entry .badge-mention { background: #ffe735; color: #302713; }
.inbox-empty { font-weight: 600; margin: 18px; }
.vdc .guild-header { background: transparent; border: none; min-height: 38px; padding: 4px 10px 0 17px; }
.vdc .guild-title { font-size: 17px; }
.vdc .channel-row { border-radius: 9px; padding: 8px 12px; margin: 1px 10px; }
.vdc .channel-row.active { background: alpha(#f2c635,0.15); box-shadow: inset 3px 0 #e6b419; }
.vdc .member-group-title { padding-left: 18px; }
.vdc .member-sidebar { border: none; padding: 0 10px; }
.vdc .user-panel { background: alpha(@window_fg_color,0.055); margin: 6px 10px 10px; padding: 4px; border: none; border-radius: 14px; }
.vdc .chat-area { border-radius: 18px; margin: 12px 12px 12px 0; border: 1px solid alpha(@window_fg_color,0.09); }
.vdc .chat-header { background: transparent; min-height: 40px; padding: 9px 16px; }
.vdc .chat-header-title { font-size: 17px; font-weight: 800; }
.vdc .chat-header .icon-btn { padding: 6px; min-width: 18px; min-height: 18px; }
.vdc .msg-row { margin-left: 14px; margin-right: 14px; border-radius: 12px; padding: 8px 14px; }
.vdc .msg-row.first-in-group { margin-top: 5px; }
.vdc .msg-row.grouped { padding: 3px 14px; }
.vdc .msg-row.own-message { background: alpha(#9468ff,0.085); }
.vdc .msg-row.own-message:hover { background: alpha(#9468ff,0.14); }
.vdc .msg-name, .vdc .msg-avatar { padding: 0; min-height: 0; min-width: 0; }
.vdc .msg-body { font-size: 15px; }
.vdc .composer-wrap { padding: 0 20px 18px; }
.vdc .composer-box { border-radius: 16px; padding: 8px; background: alpha(@window_fg_color,0.06); }
.vdc .composer-box:focus-within { border-color: #dba818; }
.vdc .composer-box .primary-btn { background: #ffe735; color: #282111; border-radius: 10px; }
"

function _resolve_theme(theme_name) {
    // Map legacy config names cleanly
    local id = theme_name
    if (id == "dark") id = "catppuccin-frappe"
    else if (id == "amoled") id = "adwaita-black"
    else if (id == "light") id = "catppuccin-latte"

    foreach (t in THEMES) {
        if (t.id == id) return t
    }
    return THEMES[0]
}

function _load_gradience_vars(rel_path) {
    if (rel_path == null) return ""
    local candidates = [rel_path, GLib.get_current_dir() + "/" + rel_path]
    try {
        local sys = import("system")
        if ("paths" in sys && "app_share" in sys.paths && sys.paths.app_share != null) {
            candidates.insert(0, sys.paths.app_share + "/" + rel_path)
        }
    } catch (e) {}
    foreach (p in candidates) {
        local f = Gio.File.new_for_path(p)
        if (!f.query_exists(null)) continue
        try {
            local raw = f.load_contents(null)[0]
            local parsed = sqgi.json.parse(raw)
            if (typeof(parsed) != "table" || !("variables" in parsed)) return ""
            local css = ""
            foreach (k, v in parsed.variables) {
                if (typeof(v) == "string" && v.len() > 0) {
                    css += "@define-color " + k + " " + v + ";\n"
                }
            }
            if ("palette" in parsed && typeof(parsed.palette) == "table") {
                foreach (prefix, shades in parsed.palette) {
                    if (typeof(shades) == "table") {
                        foreach (num, hex in shades) {
                            css += "@define-color " + prefix + num + " " + hex + ";\n"
                        }
                    }
                }
            }
            return css
        } catch (e) {
            print("[theme] failed to parse " + p + ": " + e + "\n")
        }
    }
    return ""
}

function build_css(theme_name) {
    local t = _resolve_theme(theme_name)
    local vars_css = _load_gradience_vars(t.file)
    return vars_css + "\n" + LAYOUT_CSS + VDC_CSS
}

local _provider = null

function apply_theme(theme_name) {
    local t = _resolve_theme(theme_name)

    // Let Libadwaita drive the base dark/light stylesheet natively
    try {
        local sm = Adw.StyleManager.get_default()
        if (sm != null) {
            sm.set_color_scheme(t.dark ? Adw.ColorScheme.force_dark : Adw.ColorScheme.force_light)
        }
    } catch (e) {}

    local display = Gdk.Display.get_default()
    if (display == null) return
    if (_provider == null) {
        _provider = Gtk.CssProvider.new()
        Gtk.StyleContext.add_provider_for_display(
            display,
            _provider,
            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        )
    }
    _provider.load_from_string(build_css(t.id))
}

return {
    THEMES = THEMES,
    apply_theme = apply_theme,
    build_css = build_css,
}
