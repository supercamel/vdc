local Gtk = import("Gtk","4.0")
local W = import("widgets.nut")
local Gifs = import("../gifs.nut")
local View = import("gif_view.nut")

local HEIGHT = 98, GAP = 6
local STRIDE = HEIGHT + GAP

function open(anchor, state, media, actions, select_gif, insert) {
    local pop = Gtk.Popover.new()
    pop.set_position(Gtk.PositionType.top)
    pop.set_has_arrow(false)
    local box = Gtk.Box.new(Gtk.Orientation.vertical, 8)
    box.set_size_request(394,-1)
    local search = Gtk.SearchEntry.new()
    search.set_placeholder_text("Search GIFs")
    box.append(search)
    local tabs = Gtk.Box.new(Gtk.Orientation.horizontal, 6)
    local trending = Gtk.Button.new_with_label("Trending")
    local favorites = Gtk.Button.new_with_label("★ Favorites")
    tabs.append(trending)
    tabs.append(favorites)
    box.append(tabs)
    local status = W.make_label("", "msg-time")
    status.set_max_width_chars(46)
    status.set_wrap(true)
    box.append(status)
    local scroll = Gtk.ScrolledWindow.new()
    scroll.set_policy(Gtk.PolicyType.never,Gtk.PolicyType.automatic)
    scroll.set_min_content_height(306)
    local grid = Gtk.Grid.new()
    grid.set_row_spacing(GAP)
    grid.set_column_spacing(GAP)
    grid.set_column_homogeneous(true)
    scroll.set_child(grid)
    box.append(scroll)
    pop.set_child(box)
    W.attach_popover(pop,anchor)

    local adj=scroll.get_vadjustment()
    local starred=Gifs.favorites(state)
    local list=[], slots=[], active={}, seen={}, terms=null
    local generation=0, saved=false, timer=0, pending=false, query=""
    local refresh=null, more=null
    local clear=function() {
        while (grid.get_first_child()!=null) grid.remove(grid.get_first_child())
        slots=[]
        active={}
    }
    local append_slots=function() {
        while (slots.len()<list.len()) {
            local i=slots.len()
            local cell=Gtk.Box.new(Gtk.Orientation.vertical,0)
            cell.set_size_request(164,HEIGHT)
            grid.attach(cell,i%2,i/2,1,1)
            slots.append(cell)
        }
    }
    local tile=function(item) {
        local overlay=Gtk.Overlay.new()
        local btn=Gtk.Button.new()
        btn.add_css_class("gif-tile")
        btn.set_tooltip_text(item.title)
        local view=View.image(media,item.src,164,HEIGHT,item.preview,true)
        btn.set_child(view.root)
        btn.connect("clicked",function() {
            pop.popdown()
            select_gif(item.url)
        })
        overlay.set_hexpand(true)
        overlay.set_child(btn)
        local star=Gtk.Button.new()
        star.set_halign(Gtk.Align.end)
        star.set_valign(Gtk.Align.start)
        star.add_css_class("gif-star")
        local get_star=W.weak_object(star)
        local update=function() {
            local active=Gifs.favorite_index(starred,item.url)!=null
            get_star().set_label(active ? "★" : "☆")
            get_star().set_tooltip_text(active ? "Remove from favorites" : "Add to favorites")
        }
        update()
        star.connect("clicked",function() {
            local i=Gifs.favorite_index(starred,item.url)
            if (i==null) starred.insert(0,item)
            else starred.remove(i)
            actions.save_gif_favorites()
            if (saved) {
                clear()
                append_slots()
                refresh()
            } else update()
        })
        overlay.add_overlay(star)
        return overlay
    }
    // Keep the scroll range stable, but only mount decoders near the viewport.
    refresh=function() {
        if (!list.len()) {
            if (saved) status.set_label("Star a GIF to keep it here on this device.")
            return
        }
        local first=(adj.get_value()/STRIDE).tointeger()-1
        local bottom=adj.get_value()+max(adj.get_page_size(),306)
        local end=(bottom/STRIDE).tointeger()+2
        foreach (i in active.keys()) {
            if (i/2>=first && i/2<end) continue
            slots[i].remove(slots[i].get_first_child())
            delete active[i]
        }
        for (local i=max(0,first*2);i<list.len() && i<end*2;i++) {
            if (i in active) continue
            slots[i].append(tile(list[i]))
            active[i] <- true
        }
        if (!saved && !pending && bottom+2*STRIDE >= ((list.len()+1)/2)*STRIDE) more()
    }
    local hint=function() {
        status.set_label(insert ? "Click to insert into your draft" : "Click to send · Hover to preview")
    }
    local fetch=function(term,version) {
        pending=true
        actions.search_gifs(term,function(items,err) {
            if (generation!=version || !pop.get_visible()) return
            pending=false
            if (err!=null) { terms=[]; status.set_label(err); return }
            foreach (item in items) {
                if (item.url in seen) continue
                seen[item.url] <- true
                list.append(item)
            }
            if (!list.len()) { status.set_label("No GIFs found. Try another search."); return }
            if (term!=query) status.set_label("Related GIFs · "+term)
            else hint()
            append_slots()
            refresh()
        })
    }
    more=function() {
        local version=generation
        if (terms==null) {
            pending=true
            actions.related_gifs(query,function(related) {
                if (generation!=version || !pop.get_visible()) return
                pending=false
                terms=related
                refresh()
            })
        } else if (terms.len()) {
            fetch(terms.remove(0),version)
        }
    }
    local load=function(favs, delay=0) {
        if (timer) { sqgi.source_remove(timer); timer=0 }
        local version=++generation
        saved=favs
        query=strip(search.get_text())
        pending=false
        terms=null
        list=[]
        seen={}
        clear()
        adj.set_value(0)
        foreach (b in [trending,favorites]) b.remove_css_class("primary-btn")
        if (saved) favorites.add_css_class("primary-btn")
        else if (query=="") trending.add_css_class("primary-btn")
        if (saved) {
            list=starred
            hint()
            append_slots()
            refresh()
            return
        }
        status.set_label(query=="" ? "Loading trending GIFs…" : "Searching…")
        if (delay) timer=sqgi.timeout_add(delay,function() {
            timer=0
            fetch(query,version)
            return false
        })
        else fetch(query,version)
    }
    local scroll_id=adj.connect("value-changed",refresh)
    local changed_id=search.connect("changed",function() { load(false,300) })
    local activate_id=search.connect("activate",function() { load(false) })
    search.connect("stop-search",function() { pop.popdown() })
    local trending_id=trending.connect("clicked",function() { search.set_text(""); load(false) })
    local favorites_id=favorites.connect("clicked",function() { search.set_text(""); load(true) })
    // These callbacks share the picker controls and call each other. Break
    // the references when this single-use popover closes, before clearing it.
    local closed_id=0
    closed_id=pop.connect("closed",function() {
        generation++
        list=[]
        if (timer) { sqgi.source_remove(timer); timer=0 }
        pop.disconnect(closed_id)
        adj.disconnect(scroll_id)
        search.disconnect(changed_id)
        search.disconnect(activate_id)
        trending.disconnect(trending_id)
        favorites.disconnect(favorites_id)
        clear()
        refresh=more=null
    })
    pop.popup()
    search.grab_focus()
    load(false)
    return pop
}

return {open=open}
