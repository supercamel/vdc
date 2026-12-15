// Prepare a square server icon locally. Only the settings dialog's Save
// action hands the resulting image data to the existing server edit request.
local Gio = import("Gio")
local GLib = import("GLib")
local Gtk = import("Gtk", "4.0")
local Gdk = import("Gdk", "4.0")
local Pixbuf = import("GdkPixbuf", "2.0")

function choose(win, selected) {
    local picker = Gtk.FileDialog.new()
    picker.set_title("Choose Server Icon")
    local filter = Gtk.FileFilter.new()
    filter.set_name("PNG, JPEG or GIF")
    foreach (mime in ["image/png","image/jpeg","image/gif"]) filter.add_mime_type(mime)
    picker.set_default_filter(filter)
    picker.open(win, null, function(_, result) {
        local file = null
        try { file = picker.open_finish(result) } catch (e) { return }
        if (file != null) selected(file)
    })
}

async function prepare(file, animated) {
    local info = await file.query_info_async("standard::size", Gio.FileQueryInfoFlags.none, GLib.PRIORITY_DEFAULT)
    if (info.get_size() > 32*1024*1024) throw "Choose an image smaller than 32 MB."
    local raw = (await file.load_contents_async(null))[0]
    if (raw.len() < 8) throw "Choose a PNG, JPEG or GIF image."
    local gif = raw.slice(0,6) == "GIF89a" || raw.slice(0,6) == "GIF87a"
    if (!gif && raw.slice(1,4) != "PNG" && raw.slice(0,2) != "\xff\xd8")
        throw "Choose a PNG, JPEG or GIF image."
    local loader = Pixbuf.PixbufLoader.new()
    loader.connect("size-prepared", function(width, height) {
        local longer = width > height ? width : height
        if (longer <= 1024) return
        local w = width * 1024 / longer, h = height * 1024 / longer
        loader.set_size(w > 0 ? w : 1, h > 0 ? h : 1)
    })
    try {
        loader.write_bytes(GLib.Bytes.new(raw))
    } catch (e) {
        try { loader.close() } catch (_) {}
        throw e
    }
    loader.close()
    local image = loader.get_pixbuf().apply_embedded_orientation()
    local w = image.get_width(), h = image.get_height()
    local side = w < h ? w : h
    local square = image.new_subpixbuf((w-side)/2, (h-side)/2, side, side)
    local preview = Gdk.Texture.new_for_pixbuf(square)
    local keep_gif = gif && animated
    local bytes = keep_gif ? raw : preview.save_to_png_bytes().get_data()
    local prefix = keep_gif ? "data:image/gif;base64," : "data:image/png;base64,"
    return {texture=preview, value=prefix + GLib.base64_encode(bytes), gif=gif, animated=keep_gif}
}

function editor(win, guild, media, pick) {
    local field = {changed=false, value=null, busy=false}
    local has_icon = guild.get("icon", null) != null && guild.icon != ""
    local features = guild.get("features", null)
    local animated = typeof(features)=="array" && features.find("ANIMATED_ICON")!=null
    local row = Gtk.Box.new(Gtk.Orientation.horizontal, 14)
    field.widget <- row
    local preview = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
    preview.set_size_request(76,76)
    preview.set_valign(Gtk.Align.center)
    preview.add_css_class("server-icon-preview")
    preview.set_overflow(Gtk.Overflow.hidden)
    row.append(preview)
    local picture = Gtk.Image.new()
    picture.set_pixel_size(76)
    picture.set_hexpand(true)
    preview.append(picture)
    local initials = Gtk.Label.new(media.monogram(guild.get("name","Server")))
    initials.set_hexpand(true)
    preview.append(initials)
    local details = Gtk.Box.new(Gtk.Orientation.vertical, 6)
    details.set_hexpand(true)
    row.append(details)
    local buttons = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
    details.append(buttons)
    local change = Gtk.Button.new_with_label(has_icon ? "Change Icon" : "Upload Icon")
    change.add_css_class("secondary-btn")
    buttons.append(change)
    local remove = Gtk.Button.new_with_label("Remove")
    remove.add_css_class("flat")
    buttons.append(remove)
    local undo = Gtk.Button.new_with_label("Undo")
    undo.add_css_class("flat")
    buttons.append(undo)
    local hint = Gtk.Label.new("")
    hint.set_xalign(0.0)
    hint.set_wrap(true)
    hint.set_max_width_chars(36)
    hint.add_css_class("user-panel-sub")
    details.append(hint)
    local original = null
    local show = function(texture) {
        picture.set_from_paintable(texture)
        picture.set_visible(texture != null)
        initials.set_visible(texture == null)
        remove.set_visible(has_icon && (!field.changed || field.value != null))
        undo.set_visible(field.changed)
    }
    local reset = function() {
        field.changed = false
        field.value = null
        show(original)
        hint.set_label("PNG, JPEG or GIF · Square images work best")
    }
    reset()
    if (has_icon) media.load_texture(media.guild_icon_url(guild,128),function(texture) {
        original = texture
        if (!field.changed) show(texture)
    })
    undo.connect("clicked", reset)
    remove.connect("clicked", function() {
        field.changed = true
        field.value = null
        show(null)
        hint.set_label("Icon will be removed when you save.")
    })
    change.connect("clicked", function() {
        pick(win, function(file) {
            field.busy = true
            buttons.set_sensitive(false)
            hint.set_label("Preparing preview…")
            prepare(file, animated).then(function(result) {
                field.changed = true
                field.value = result.value
                show(result.texture)
                hint.set_label(result.animated ? "GIF selected · Preview shows the first frame" :
                    result.gif ? "This server supports a static icon. Using the first frame." : "Preview of the square icon")
                field.busy = false
                buttons.set_sensitive(true)
            }).catch(function(e) {
                hint.set_label("Could not load icon. " + e)
                field.busy = false
                buttons.set_sensitive(true)
            })
        })
    })
    return field
}

return {editor=editor, choose=choose, prepare=prepare}
