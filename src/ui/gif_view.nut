// A bounded preview for Discord GIFs, including silent gifv video embeds.
local Gtk = import("Gtk","4.0")
local Gdk = import("Gdk","4.0")
local Pixbuf = import("GdkPixbuf","2.0")
local Animation = import("animation.nut")
local Viewer = import("image_viewer.nut")
local MediaPlayer = import("media_player.nut")
local W = import("widgets.nut")

function image(media, url, width, height, poster=null, hover=false, video=false) {
    local root = Gtk.Overlay.new()
    root.set_size_request(width,height)
    root.set_overflow(Gtk.Overflow.hidden)
    root.add_css_class("gif-preview")
    local label=Gtk.Label.new("GIF")
    label.add_css_class("msg-time")
    root.set_child(label)
    local pic=Gtk.Picture.new()
    pic.set_content_fit(hover ? Gtk.ContentFit.cover : Gtk.ContentFit.contain)
    pic.set_can_shrink(true)
    root.add_overlay(pic)
    local low=url.tolower()
    local movie=video || low.find(".mp4")!=null || low.find(".webm")!=null
    // Only the caller holds the root. Its signal handlers share the media
    // state and can retain children without retaining the whole preview.
    local view={texture=null,path=null,animation=null}
    local get_root=W.weak_object(root)
    local get_pic=W.weak_object(pic)
    local cancel=null, stream=null, started=false, playing=!hover
    local stop=function() {
        if (cancel!=null) cancel()
        cancel=null
        if (stream!=null) stream.pause()
    }
    local play=function() {
        local widget=get_root()
        if (!playing || widget==null || !widget.get_mapped()) return
        if (stream!=null) {
            pic.set_paintable(stream)
            stream.play()
        } else if (view.animation!=null && !view.animation.is_static_image() && cancel==null) {
            cancel=Animation.start(pic,view.animation)
        }
    }
    local fallback=function() {
        label.set_label("Preview unavailable")
        if (poster!=null && poster!=url) media.load_texture(poster,function(tex) {
            local target=get_pic()
            if (tex!=null && target!=null) {
                view.texture=tex
                target.set_paintable(tex)
                label.set_visible(false)
            }
        })
    }
    local load=function() {
        if (started) { play(); return }
        started=true
        media.download_file(url,movie ? "mp4" : "img",function(path,err) {
            local widget=get_root()
            if (widget==null || !widget.get_mapped()) { started=false; return }
            if (path==null) { fallback(); return }
            view.path=path
            try {
                if (movie) {
                    stream=Gtk.MediaFile.new_for_filename(path)
                    local get_stream=W.weak_object(stream)
                    stream.connect("notify::error", function(...) {
                        if (get_stream().get_error()!=null) {
                            label.set_visible(true)
                            fallback()
                        }
                    })
                    stream.set_muted(true)
                    stream.set_loop(true)
                    if (poster!=null && hover) media.load_texture(poster,function(tex) {
                        if (tex==null) return
                        view.texture=tex
                        if (!playing) pic.set_paintable(tex)
                    })
                    if (!playing && poster==null) pic.set_paintable(stream)
                } else {
                    view.animation=Pixbuf.PixbufAnimation.new_from_file(path)
                    view.texture=Gdk.Texture.new_for_pixbuf(view.animation.get_static_image())
                    pic.set_paintable(view.texture)
                }
                label.set_visible(false)
                play()
            } catch(e) { fallback() }
        })
    }
    root.connect("map",load)
    root.connect("unmap",stop)
    if (hover) {
        local motion=Gtk.EventControllerMotion.new()
        motion.connect("enter",function(x,y) { playing=true; play() })
        motion.connect("leave",function() {
            playing=false
            stop()
            if (view.texture!=null) pic.set_paintable(view.texture)
        })
        root.add_controller(motion)
    }
    return {root=root}.setdelegate(view)
}

function inline_gif(media, parent, url, title=null, poster=null, video=false) {
    local view=image(media,url,320,212,poster,false,video)
    local button=Gtk.Button.new()
    button.add_css_class("gif-tile")
    button.set_halign(Gtk.Align.start)
    button.set_tooltip_text("Open GIF")
    button.set_child(view.root)
    button.connect("clicked",function() {
        if (video && view.path!=null) MediaPlayer.open_video_theater(parent,view.path,"GIF")
        else if (view.texture!=null) Viewer.open_viewer(parent,media,url,view.texture,title,view.animation)
    })
    return button
}

return {image=image, inline_gif=inline_gif}
