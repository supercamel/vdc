// Keep ordinary messages on the lightweight Gtk.Label path. TextView anchors
// let custom images wrap with the surrounding text and inline formatting.
local Gtk = import("Gtk", "4.0")
local GLib = import("GLib")
local Gdk = import("Gdk", "4.0")
local Pango = import("Pango")
local Emoji = import("../emoji.nut")
local MD = import("../markdown.nut")

local Animation = import("animation.nut")

function icon(media, e, size) {
    local name = ":" + e.name + ":"
    local box = Gtk.Box.new(Gtk.Orientation.horizontal, 0)
    box.set_tooltip_text(name)
    local image = Gtk.Image.new()
    image.set_pixel_size(size)
    image.set_size_request(size, size)
    box.append(image)
    local fallback = function() {
        box.remove(image)
        local label = Gtk.Label.new(name)
        label.set_ellipsize(Pango.EllipsizeMode.end)
        label.set_width_chars(name.len() > 16 ? 16 : name.len())
        box.append(label)
    }
    local id = e.id.tostring()
    if (!Emoji.valid_id(id)) { fallback(); return box }
    local load_still = function() {
        media.load_texture(media.emoji_url(id), function(tex) {
            if (tex != null) image.set_from_paintable(tex)
            else fallback()
        })
    }
    if (e.get("animated", false)) {
        media.download_file(media.emoji_url(id, true), "gif", function(path, err) {
            if (path != null) {
                try {
                    local anim = import("GdkPixbuf", "2.0").PixbufAnimation.new_from_file(path)
                    if (!anim.is_static_image()) Animation.animate(image, anim)
                    else image.set_from_paintable(Gdk.Texture.new_for_pixbuf(anim.get_static_image()))
                    return
                } catch (e) {}
            }
            load_still()
        })
    } else load_still()
    return box
}

function rich_text(markup, images, media, size) {
    local view = Gtk.TextView.new()
    view.set_editable(false)
    view.set_cursor_visible(false)
    view.set_wrap_mode(Gtk.WrapMode.word_char)
    view.add_css_class("inline-emoji")
    // GtkLabel handles hyperlink attributes that Pango alone does not.
    // Use one placeholder per anchor to keep Unicode character offsets stable.
    local marker = "\uFFFC"
    markup = markup.replace(marker, "\uFFFD")
    local pieces = [], children = [], pos = 0, index = 0
    while (pos < markup.len()) {
        local em = markup.find("<emoji/>", pos)
        local link = markup.find("<a href=", pos)
        if (em == null && link == null) break
        if (link != null && (em == null || link < em)) {
            local end = markup.find("</a>", link)
            if (end == null) break
            pieces.append(markup.slice(pos, link))
            local label = Gtk.Label.new("")
            label.set_markup(markup.slice(link, end+4))
            label.set_ellipsize(Pango.EllipsizeMode.middle)
            local chars = GLib.utf8_strlen(label.get_text(), -1)
            label.set_width_chars(chars > 34 ? 34 : chars)
            children.append(label)
            pos = end + 4
        } else {
            pieces.append(markup.slice(pos, em))
            children.append(icon(media, images[index++], size))
            pos = em + 8
        }
    }
    pieces.append(markup.slice(pos))
    local buf = view.get_buffer()
    buf.insert_markup(buf.get_end_iter(), pieces.join(marker), -1)
    local plain = buf.get_text(buf.get_start_iter(), buf.get_end_iter(), false)
    local offset = 0
    pos = 0
    foreach (child in children) {
        local at = plain.find(marker, pos)
        if (at == null) break
        offset += GLib.utf8_strlen(plain.slice(pos, at), -1)
        buf.delete(buf.get_iter_at_offset(offset), buf.get_iter_at_offset(offset+1))
        local anchor = buf.create_child_anchor(buf.get_iter_at_offset(offset))
        view.add_child_at_anchor(child, anchor)
        offset++
        pos = at + marker.len()
    }
    return view
}

// A child anchor occupies one character in the buffer. Restore its visible
// link or emoji name instead of copying an object replacement character.
function selected_text(view, start, end) {
    local buf = view.get_buffer()
    local text = buf.get_slice(buf.get_iter_at_offset(start), buf.get_iter_at_offset(end), false)
    local marker = "\uFFFC"
    local parts = [], pos = 0
    for (local at = text.find(marker); at != null; at = text.find(marker, pos)) {
        local prefix = text.slice(pos, at)
        parts.append(prefix)
        start += GLib.utf8_strlen(prefix, -1)
        local child = buf.get_iter_at_offset(start).get_child_anchor().get_widgets()[0]
        local name = child.get_tooltip_text()
        parts.append(name != null ? name : child.get_text())
        start++
        pos = at + marker.len()
    }
    parts.append(text.slice(pos))
    return parts.join("")
}

function body(text, state, gid, media, css = "msg-body", edited = false, max_chars = null) {
    local images = []
    local markup = MD.discord_to_pango(text, state, gid, images)
    local size = images.len() > 0 && strip(markup.replace("<emoji/>", "")) == "" ? 44 : 22
    if (edited) markup += " <span size=\"x-small\" foreground=\"#80848e\">(edited)</span>"
    local widget = null
    if (images.len()) {
        widget = rich_text(markup, images, media, size)
    } else {
        widget = Gtk.Label.new("")
        widget.set_xalign(0.0)
        widget.set_wrap(true)
        widget.set_wrap_mode(Pango.WrapMode.word_char)
        widget.set_natural_wrap_mode(Gtk.NaturalWrapMode.none)
        widget.set_selectable(true)
        if (max_chars != null) widget.set_max_width_chars(max_chars)
        widget.set_markup(markup)
    }
    widget.add_css_class(css)
    return widget
}

return {icon=icon, body=body, selected_text=selected_text}
