// Created only when a globe is clicked, directly after the message or
// immediately above the editor. Removing the bar invalidates pending results.
local Gtk = import("Gtk", "4.0")
local Pango = import("Pango")
local W = import("widgets.nut")
local Translation = import("../translation.nut")

function searchable_dropdown() {
    // GtkDropDown needs a string expression for search. GtkBuilder can
    // construct the GtkPropertyExpression without marshalling a GType.
    local xml = @"<interface><object class=""GtkDropDown"" id=""language"">
        <property name=""expression""><lookup name=""string"" type=""GtkStringObject""/></property>
    </object></interface>"
    return Gtk.Builder.new_from_string(xml, -1).get_object("language")
}

function picker(source, code) {
    local names = source ? ["Auto"] : []
    foreach (entry in Translation.languages) names.append(entry[1])
    local model = Gtk.StringList.new(names)
    local choice = searchable_dropdown()
    choice.set_model(model)
    choice.set_enable_search(true)
    // Let the selected name shrink in narrow chats. Keep the full names
    // and selection ticks in the searchable list.
    local compact = Gtk.SignalListItemFactory.new()
    compact.connect("bind", function(item) {
        local name = item.get_item().get_string()
        local label = W.make_label(name, null, true)
        // Keep the variant visible when both names start with "Chinese".
        if (name.find("Chinese (") == 0) label.set_ellipsize(Pango.EllipsizeMode.start)
        label.set_tooltip_text(name)
        item.set_child(label)
    })
    choice.set_list_factory(choice.get_factory())
    choice.set_factory(compact)
    choice.set_tooltip_text(source ? "Translate from · Auto detects the language" : "Translate to")
    local index = names.find(Translation.language(code))
    choice.set_selected(index != null ? index : names.find(source ? "Auto" : "English"))
    return choice
}

function close(anchor) {
    local bar = anchor.get_next_sibling()
    if (bar == null || !bar.has_css_class("translation-bar")) return false
    bar.get_parent().remove(bar)
    return true
}

function toggle(anchor, config, actions, read, apply = null, on_busy = null) {
    if (close(anchor)) return
    local key = apply == null ? "message_translation" : "draft_translation"
    local prefs = config.get(key, null)
    if (typeof(prefs) != "table") prefs = {}
    local bar = Gtk.Box.new(Gtk.Orientation.vertical, 3)
    bar.add_css_class("translation-bar")
    local line = Gtk.Box.new(Gtk.Orientation.horizontal, 4)
    local controls = Gtk.Box.new(Gtk.Orientation.horizontal, 5)
    local source = picker(true, prefs.get("source", null))
    local target = picker(false, prefs.get("target", null))
    controls.append(source)
    controls.append(Gtk.Label.new("→"))
    controls.append(target)
    local run = Gtk.Button.new_with_label("Translate via Google")
    run.add_css_class("flat")
    run.set_tooltip_text(apply == null ? "Send this message text to Google Translate" :
        "Translate this draft with Google and keep editing · Ctrl+Z to undo")
    controls.append(run)
    line.append(controls)
    local summary = Gtk.Button.new()
    local caption = W.make_label("", null, true)
    summary.set_child(caption)
    summary.add_css_class("flat")
    summary.set_tooltip_text("Change translation languages")
    summary.set_visible(false)
    line.append(summary)
    local dismiss = Gtk.Button.new_from_icon_name("window-close-symbolic")
    dismiss.add_css_class("flat")
    dismiss.set_tooltip_text("Close translation")
    line.append(dismiss)
    bar.append(line)
    local output = W.make_label("")
    output.set_selectable(true)
    output.set_wrap(true)
    output.set_wrap_mode(Pango.WrapMode.word_char)
    output.set_natural_wrap_mode(Gtk.NaturalWrapMode.none)
    output.set_visible(false)
    bar.append(output)

    local get_bar = W.weak_object(bar), get_controls = W.weak_object(controls)
    local get_source = W.weak_object(source), get_target = W.weak_object(target)
    local get_run = W.weak_object(run), get_summary = W.weak_object(summary)
    local busy = function(value) {
        get_controls().set_sensitive(!value)
        get_run().set_label(value ? "Translating…" : "Translate via Google")
        if (on_busy != null) on_busy(value)
    }
    if (on_busy != null) bar.connect("notify::parent", function(_) {
        if (get_bar().get_parent() == null) on_busy(false)
    })
    local pair = function() {
        local i = get_source().get_selected(), j = get_target().get_selected()
        return {source=i == 0 ? "auto" : Translation.languages[i-1][0], target=Translation.languages[j][0]}
    }
    local remember = function(...) {
        config[key] <- pair()
        actions.save_translation_languages()
        output.set_visible(false)
    }
    source.connect("notify::selected", remember)
    target.connect("notify::selected", remember)
    dismiss.connect("clicked", function() {
        local panel = get_bar()
        panel.get_parent().remove(panel)
    })
    summary.connect("clicked", function() {
        get_summary().set_visible(false)
        get_controls().set_visible(true)
    })
    run.connect("clicked", function() {
        local text = read(), lang = pair()
        if (!get_controls().get_sensitive() || text == null || strip(text) == "") return
        output.set_visible(false)
        busy(true)
        local done = function(result, error) {
            local panel = get_bar()
            if (panel == null || panel.get_parent() == null) return
            busy(false)
            if (text != read()) return
            if (error != null) {
                output.set_label(error)
            } else if (apply != null) {
                panel.get_parent().remove(panel)
                apply(result.text)
                return
            } else {
                local detected = Translation.language(result.source)
                local from = detected != null ? detected : Translation.language(lang.source)
                caption.set_label(from + " → " + Translation.language(lang.target) + "  ▾")
                get_controls().set_visible(false)
                get_summary().set_visible(true)
                output.set_label(result.text)
            }
            output.set_visible(true)
        }
        actions.translate(text, lang.source, lang.target)
            .then(function(result) { done(result, null) })
            .catch(function(e) { done(null, e.tostring()) })
    })
    anchor.get_parent().insert_child_after(bar, anchor)
}

return {toggle=toggle, close=close}
