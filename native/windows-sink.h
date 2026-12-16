// GTK's paintable marshals each decoded texture to the GTK main thread.
#include <gst/app/gstappsink.h>
#include <gst/video/video.h>

static GstFlowReturn present_sample(GtkGstPaintable *paintable, GstSample *sample)
{
    if (!sample) return GST_FLOW_EOS;
    GstVideoInfo info;
    GstVideoFrame frame;
    if (!gst_video_info_from_caps(&info, gst_sample_get_caps(sample)) ||
        !gst_video_frame_map(&frame, &info, gst_sample_get_buffer(sample), GST_MAP_READ)) {
        gst_sample_unref(sample);
        return GST_FLOW_ERROR;
    }
    int w = GST_VIDEO_FRAME_WIDTH(&frame), h = GST_VIDEO_FRAME_HEIGHT(&frame);
    int stride = GST_VIDEO_FRAME_PLANE_STRIDE(&frame, 0);
    // Copy only visible bytes so the decoder can immediately reuse the buffer.
    gsize row = (gsize)w * 4;
    guint8 *pixels = g_malloc_n(h, row);
    const guint8 *src = GST_VIDEO_FRAME_PLANE_DATA(&frame, 0);
    for (int y = 0; y < h; y++)
        memcpy(pixels + y * row, src + (gssize)y * stride, row);
    gst_video_frame_unmap(&frame);
    gst_sample_unref(sample);
    GBytes *bytes = g_bytes_new_take(pixels, h * row);
    GdkTexture *texture = gdk_memory_texture_new(w, h, GDK_MEMORY_R8G8B8A8, bytes, row);
    graphene_rect_t viewport = GRAPHENE_RECT_INIT(0, 0, w, h);
    gtk_gst_paintable_queue_set_texture(paintable, texture, 1.0, &viewport);
    g_object_unref(texture);
    g_bytes_unref(bytes);
    return GST_FLOW_OK;
}

static GstFlowReturn on_sample(GstAppSink *sink, gpointer data)
{
    return present_sample(data, gst_app_sink_pull_sample(sink));
}

static GstFlowReturn on_preroll(GstAppSink *sink, gpointer data)
{
    return present_sample(data, gst_app_sink_pull_preroll(sink));
}

static GstElement *vdc_video_sink(GtkGstPaintable *paintable)
{
    GstAppSinkCallbacks callbacks = {.new_sample = on_sample, .new_preroll = on_preroll};
    GstElement *sink = gst_element_factory_make("appsink", NULL);
    if (!sink) return NULL;
    GstCaps *caps = gst_caps_from_string("video/x-raw,format=RGBA,pixel-aspect-ratio=1/1");
    gst_app_sink_set_caps(GST_APP_SINK(sink), caps);
    gst_caps_unref(caps);
    gst_app_sink_set_callbacks(GST_APP_SINK(sink), &callbacks, g_object_ref(paintable), g_object_unref);
    return sink;
}
