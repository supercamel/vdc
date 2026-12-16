// The two decorative layers sit behind the scroller. They never receive
// input or change the opacity of messages, attachments or controls.
local Gtk = import("Gtk", "4.0")
local Gdk = import("Gdk", "4.0")
local Gio = import("Gio")
local W = import("widgets.nut")
local Config = import("../config.nut")

local textures = ["none", "dots", "grid", "diagonal", "weave"]

function options(raw) {
    local result = Config.default_config().chat_background
    if (typeof(raw) == "table") {
        foreach (key, value in result) {
            if (typeof(raw.get(key, null)) == typeof(value)) result[key] = raw[key]
        }
    }
    foreach (key in ["opacity", "texture_opacity"]) result[key] = min(100, max(0, result[key]))
    if (textures.find(result.texture) == null) result.texture = "none"
    return result
}

function layers(initial) {
    local root = Gtk.Overlay.new()
    root.set_overflow(Gtk.Overflow.hidden)
    local image = Gtk.Box.new(Gtk.Orientation.vertical, 0)
    image.set_can_target(false)
    root.set_child(image)
    local pattern = Gtk.Box.new(Gtk.Orientation.vertical, 0)
    pattern.set_can_target(false)
    root.add_overlay(pattern)
    local provider = Gtk.CssProvider.new()
    image.get_style_context().add_provider(provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    local previous = null
    local update = function(raw) {
        local cfg = options(raw)
        if (previous == null || previous.image != cfg.image || previous.tile != cfg.tile) {
            local css = ""
            if (cfg.image != "") {
                local file = Gio.File.new_for_path(cfg.image)
                if (file.query_exists(null)) {
                    local layout = cfg.tile ? "repeat" : "no-repeat center / cover"
                    css = "box { background: url(\"" + file.get_uri() + "\") " + layout + "; }"
                }
            }
            provider.load_from_string(css)
            image.set_visible(css != "")
        }
        if (previous != null) pattern.remove_css_class("texture-" + previous.texture)
        pattern.add_css_class("texture-" + cfg.texture)
        pattern.set_visible(cfg.texture != "none")
        image.set_opacity(cfg.opacity / 100.0)
        pattern.set_opacity(cfg.texture_opacity / 100.0)
        previous = cfg
    }
    update(initial)
    return {root=root, update=update}
}

function choose(win, selected) {
    local picker = Gtk.FileDialog.new()
    picker.set_title("Choose chat background")
    local filter = Gtk.FileFilter.new()
    filter.set_name("PNG, JPEG or WebP")
    foreach (mime in ["image/png", "image/jpeg", "image/webp"]) filter.add_mime_type(mime)
    picker.set_default_filter(filter)
    picker.open(win, null, function(_, result) {
        local file = null
        try { file = picker.open_finish(result) } catch (e) { return }
        if (file != null) selected(file)
    })
}

function opacity_row(value, changed) {
    local row = Gtk.Box.new(Gtk.Orientation.horizontal, 10)
    row.append(W.make_label("Opacity", "chat-header-topic"))
    local slider = Gtk.Scale.new_with_range(Gtk.Orientation.horizontal, 0, 100, 1)
    slider.set_hexpand(true)
    slider.set_value(value)
    row.append(slider)
    local percent = Gtk.Label.new(value + "%")
    percent.set_width_chars(5)
    row.append(percent)
    local get_slider = W.weak_object(slider)
    slider.connect("value-changed", function() {
        local n = get_slider().get_value().tointeger()
        percent.set_label(n + "%")
        changed(n)
    })
    return row
}

function settings(win, state, actions, pick = choose) {
    local cfg = options(state.config.get("chat_background", null))
    local expander = Gtk.Expander.new("Chat background")
    local box = Gtk.Box.new(Gtk.Orientation.vertical, 6)
    box.set_margin_top(10)
    expander.set_child(box)
    local preview = layers(cfg)
    preview.root.add_css_class("background-preview")
    preview.root.set_size_request(-1, 84)
    local sample = Gtk.Label.new("Message preview")
    sample.add_css_class("msg-body")
    preview.root.add_overlay(sample)
    box.append(preview.root)
    local buttons = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    local select = Gtk.Button.new_with_label("Choose image…")
    local tile = Gtk.CheckButton.new_with_label("Tile")
    tile.set_active(cfg.tile)
    local clear = Gtk.Button.new_with_label("Remove image")
    clear.add_css_class("flat")
    foreach (button in [select, tile, clear]) buttons.append(button)
    box.append(buttons)
    local hint = W.make_label("", "chat-header-topic", true)
    box.append(hint)
    local save = function() {
        preview.update(cfg)
        actions.set_chat_background(clone cfg)
    }
    local strength = opacity_row(cfg.opacity, function(n) { cfg.opacity = n; save() })
    box.append(strength)
    local get_clear = W.weak_object(clear), get_tile = W.weak_object(tile)
    local refresh = function() {
        local enabled = cfg.image != ""
        get_clear().set_visible(enabled)
        get_tile().set_visible(enabled)
        strength.set_visible(enabled)
        hint.set_visible(enabled)
        if (enabled) {
            local file = Gio.File.new_for_path(cfg.image)
            hint.set_label(file.query_exists(null) ? file.get_basename() : "Image missing. Choose another file.")
        }
    }
    refresh()
    local parent = W.weak_object(win)
    select.connect("clicked", function() {
        pick(parent(), function(file) {
            if (parent() == null || get_tile() == null) return
            try {
                if (file.get_path() == null) throw "Not local"
                Gdk.Texture.new_from_file(file)
            } catch (e) {
                hint.set_visible(true)
                hint.set_label("Choose a readable local PNG, JPEG or WebP image.")
                return
            }
            cfg.image = file.get_path()
            refresh()
            save()
        })
    })
    clear.connect("clicked", function() { cfg.image = ""; refresh(); save() })
    tile.connect("toggled", function() { cfg.tile = get_tile().get_active(); save() })

    local texture_row = Gtk.Box.new(Gtk.Orientation.horizontal, 8)
    texture_row.append(W.make_label("Texture"))
    local texture = Gtk.DropDown.new_from_strings(["None", "Dots", "Grid", "Diagonal", "Weave"])
    texture.set_selected(textures.find(cfg.texture))
    texture.set_hexpand(true)
    texture_row.append(texture)
    box.append(texture_row)
    local intensity = opacity_row(cfg.texture_opacity, function(n) { cfg.texture_opacity = n; save() })
    intensity.set_visible(cfg.texture != "none")
    box.append(intensity)
    local get_texture = W.weak_object(texture)
    texture.connect("notify::selected", function(_) {
        cfg.texture = textures[get_texture().get_selected()]
        intensity.set_visible(cfg.texture != "none")
        save()
    })
    return expander
}

return {layers=layers, settings=settings, options=options}
