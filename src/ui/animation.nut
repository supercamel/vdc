// Share the same frame clock logic across custom emoji, GIF tiles and the viewer.
local Gdk = import("Gdk", "4.0")
local W = import("widgets.nut")

function start(widget, animation, picture = true) {
    local iter = animation.get_iter(null)
    local timer = 0, tick = null
    tick = function() {
        timer = 0
        if (iter == null || !widget.get_mapped()) return false
        iter.advance(null)
        local texture = Gdk.Texture.new_for_pixbuf(iter.get_pixbuf())
        if (picture) widget.set_paintable(texture)
        else widget.set_from_paintable(texture)
        local delay = iter.get_delay_time()
        if (delay >= 0) timer = sqgi.timeout_add(delay < 33 ? 33 : delay, tick)
        return false
    }
    tick()
    return function() {
        if (timer) sqgi.source_remove(timer)
        timer = 0
        iter = tick = null
    }
}

function animate(widget, animation, picture = false) {
    local stop = null
    local target = W.weak_object(widget)
    local play = function() { if (stop == null) stop = start(target(), animation, picture) }
    widget.connect("map", play)
    widget.connect("unmap", function() {
        if (stop != null) stop()
        stop = null
    })
    if (widget.get_mapped()) play()
}

return {start=start, animate=animate}
