// GTK owns a single primary selection. Leave local drags to the text widget,
// then take over at the feed level when a drag reaches another message.
local Gtk = import("Gtk", "4.0")
local Gdk = import("Gdk", "4.0")
local GLib = import("GLib")
local Pango = import("Pango")
local W = import("widgets.nut")
local Inline = import("inline_emoji.nut")

// Pango label attributes use UTF-8 bytes, TextBuffer iterators use characters.
function body_length(body) {
    return body.has_css_class("inline-emoji") ? body.get_buffer().get_char_count() : body.get_text().len()
}

function clear_native(body) {
    if (body.has_css_class("inline-emoji")) {
        local buf = body.get_buffer()
        if (!buf.get_has_selection()) return false
        buf.place_cursor(buf.get_iter_at_mark(buf.get_insert()))
    } else {
        local bounds = body.get_selection_bounds()
        if (bounds[0] == bounds[1]) return false
        body.select_region(bounds[1], bounds[1])
    }
    return true
}

function over_body(scroll, x, y) {
    local target = scroll.pick(x, y, 0)
    while (target != null && !target.has_css_class("msg-body")) target = target.get_parent()
    return target != null
}

function offset_at(body, x, y) {
    if (body.has_css_class("inline-emoji")) {
        local pos = body.window_to_buffer_coords(Gtk.TextWindowType.widget, x.tointeger(), y.tointeger())
        local hit = body.get_iter_at_position(pos[0], pos[1])
        return hit[0].get_offset() + hit[1]
    }
    local pos = body.get_layout_offsets()
    local hit = body.get_layout().xy_to_index(((x - pos[0]) * Pango.SCALE).tointeger(),
        ((y - pos[1]) * Pango.SCALE).tointeger())
    if (!hit[1]) return hit[0]
    return hit[0] + GLib.utf8_substring(body.get_text().slice(hit[0]), 0, hit[1]).len()
}

function highlight(body, start = 0, end = 0) {
    if (body.has_css_class("inline-emoji")) {
        local buf = body.get_buffer()
        local tag = buf.get_tag_table().lookup("chat-selection")
        if (tag != null) buf.remove_tag(tag, buf.get_start_iter(), buf.get_end_iter())
        if (start == end) return
        if (tag == null) {
            tag = Gtk.TextTag.new("chat-selection")
            tag.background = "#375fba"
            tag.foreground = "#ffffff"
            buf.get_tag_table().add(tag)
        }
        buf.apply_tag(tag, buf.get_iter_at_offset(start), buf.get_iter_at_offset(end))
    } else {
        local range = start + " " + end + " "
        body.set_attributes(start == end ? null : Pango.AttrList.from_string(
            range + "background #375fba\n" + range + "foreground #ffffff"))
    }
}

class ChatSelection {
    chat = null
    click = null
    keys = null
    drag = null
    anchor = null
    claimed = false
    selected = null
    pointer_x = 0
    pointer_y = 0
    timer = 0

    constructor(view) {
        chat = view
        selected = {}
        local self = this
        local focus = Gtk.EventControllerFocus.new()
        focus.connect("leave", function() { self.clear() })
        view.scroll.add_controller(focus)

        // Blank space and headers don't take focus. Clear before GTK starts
        // a new selection, without claiming the click or breaking Shift-click.
        click = Gtk.GestureClick.new()
        click.set_button(1)
        click.set_propagation_phase(Gtk.PropagationPhase.capture)
        click.connect("pressed", function(n, x, y) {
            if (n != 1 || (self.click.get_current_event_state() & Gdk.ModifierType.shift_mask)) return
            if (focus.contains_focus() || self.selected.len()) self.clear()
        })
        view.parent_win.add_controller(click)

        local origin_x = 0, origin_y = 0
        drag = Gtk.GestureDrag.new()
        drag.set_button(1)
        drag.set_propagation_phase(Gtk.PropagationPhase.capture)
        drag.connect("drag-begin", function(x, y) {
            local device = self.drag.get_device()
            if (device != null && device.get_source() == Gdk.InputSource.touchscreen) return
            if (!over_body(view.scroll, x, y)) return
            origin_x = x
            origin_y = y
            self.anchor = self.point(x, y)
        })
        drag.connect("drag-update", function(dx, dy) {
            if (self.anchor == null) return
            self.pointer_x = origin_x + dx
            self.pointer_y = origin_y + dy
            self.extend()
            self.autoscroll()
        })
        drag.connect("drag-end", function(dx, dy) { self.stop() })
        view.scroll.add_controller(drag)

        keys = Gtk.EventControllerKey.new()
        keys.set_propagation_phase(Gtk.PropagationPhase.capture)
        keys.connect("key-pressed", function(key, code, mods) {
            if (key == Gdk.KEY_Escape) return self.clear()
            if (!self.selected.len()) return false
            if ((mods & Gdk.ModifierType.control_mask) &&
                (key == Gdk.KEY_c || key == Gdk.KEY_C || key == Gdk.KEY_Insert)) {
                W.copy_to_clipboard(self.text())
                return true
            }
            return false
        })
        view.scroll.add_controller(keys)

        local right = Gtk.GestureClick.new()
        right.set_button(3)
        right.set_propagation_phase(Gtk.PropagationPhase.capture)
        right.connect("pressed", function(n, x, y) {
            if (!self.selected.len() || !over_body(view.scroll, x, y)) return
            local hit = self.point(x, y)
            if (hit == null || !(hit.id in self.selected)) return
            local part = self.selected[hit.id]
            if (hit.offset < part.start || hit.offset > part.end) return
            right.set_state(Gtk.EventSequenceState.claimed)
            local value = self.text()
            local pop = Gtk.Popover.new()
            local rect = Gdk.Rectangle()
            foreach (k, v in {x=x.tointeger(), y=y.tointeger(), width=1, height=1}) rect[k] = v
            pop.set_pointing_to(rect)
            local btn = Gtk.Button.new_with_label("Copy")
            btn.connect("clicked", function() { W.copy_to_clipboard(value); pop.popdown() })
            pop.set_child(btn)
            W.attach_popover(pop, view.scroll)
            pop.popup()
        })
        view.scroll.add_controller(right)
    }

    function stop() {
        if (timer) sqgi.source_remove(timer)
        timer = 0
        anchor = null
        claimed = false
    }

    function clear() {
        stop()
        local cleared = selected.len() > 0
        foreach (part in selected) highlight(part.body)
        selected = {}
        foreach (body in chat.feed_bodies) {
            if (clear_native(body)) cleared = true
        }
        return cleared
    }

    // Resolve against the current allocation, including scroll and late media changes.
    // Gaps between message bodies count as the end of the preceding message.
    function point(x, y) {
        local first = null
        for (local i = chat.feed_messages.len() - 1; i >= chat.feed_first; i--) {
            local id = chat.feed_messages[i].id
            if (!(id in chat.feed_bodies)) continue
            local body = chat.feed_bodies[id]
            if (!body.get_mapped() || body.get_height() == 0) continue
            local pos = chat.scroll.translate_coordinates(body, x, y)
            if (pos[1] >= 0) {
                local offset = pos[1] >= body.get_height() ? body_length(body) : offset_at(body, pos[0], pos[1])
                return {id=id, index=i, offset=offset}
            }
            first = {id=id, index=i, offset=0}
        }
        return first
    }

    function extend() {
        local hit = point(pointer_x, pointer_y)
        if (hit == null || !(anchor.id in chat.feed_bodies)) return
        if (!claimed) {
            if (hit.id == anchor.id) return
            claimed = true
            drag.set_state(Gtk.EventSequenceState.claimed)
            clear_native(chat.feed_bodies[anchor.id])
        }
        // Prepending a page can move the anchor without changing its message.
        local msgs = chat.feed_messages
        if (anchor.index >= msgs.len() || msgs[anchor.index].id != anchor.id) {
            anchor.index = chat.feed_first
            while (anchor.index < msgs.len() && msgs[anchor.index].id != anchor.id) anchor.index++
            if (anchor.index == msgs.len()) return clear()
        }
        local reverse = hit.index < anchor.index || (hit.index == anchor.index && hit.offset < anchor.offset)
        local first = reverse ? hit : anchor
        local last = reverse ? anchor : hit
        local next = {}
        for (local i = first.index; i <= last.index; i++) {
            local id = msgs[i].id
            if (!(id in chat.feed_bodies)) continue
            local body = chat.feed_bodies[id]
            local old = selected.get(id, null)
            local from = i == first.index ? first.offset : 0
            local to = i == last.index ? last.offset : body_length(body)
            if (to <= from) continue
            if (old == null || old.body != body || old.start != from || old.end != to) {
                highlight(body, from, to)
                old = {body=body, start=from, end=to}
            }
            next[id] <- old
        }
        foreach (id, old in selected) if (!(id in next)) highlight(old.body)
        selected = next
    }

    function text() {
        local lines = []
        for (local i = chat.feed_first; i < chat.feed_messages.len(); i++) {
            local id = chat.feed_messages[i].id
            if (!(id in selected)) continue
            local part = selected[id]
            if (part.body.has_css_class("inline-emoji"))
                lines.append(Inline.selected_text(part.body, part.start, part.end))
            else lines.append(part.body.get_text().slice(part.start, part.end))
        }
        return lines.join("\n")
    }

    function autoscroll() {
        if (timer || (pointer_y >= 16 && pointer_y <= chat.scroll.get_height() - 16)) return
        local self = this
        timer = sqgi.timeout_add(35, function() {
            local step = self.pointer_y < 16 ? -16 : self.pointer_y > self.chat.scroll.get_height() - 16 ? 16 : 0
            if (!step) { self.timer = 0; return false }
            local adj = self.chat.scroll.get_vadjustment()
            adj.set_value(adj.get_value() + step)
            self.extend()
            return true
        })
    }
}

return {ChatSelection=ChatSelection}
