#include "media.h"
#include <gst/video/video-event.h>
#include <math.h>
#include <stdio.h>
#ifdef G_OS_WIN32
#include <fcntl.h>
#include <io.h>
#define MIC "wasapi2src"
#define SPEAKER "wasapi2sink"
#else
#include <libportal/portal.h>
#include <unistd.h>
#define MIC "pulsesrc"
#define SPEAKER "pulsesink"
#endif

// Only the worker reads stdin. Neither a blocked pipe nor a Win32 console
// handle can stall the main context waiting for another control message.
static GAsyncQueue *input;
static gpointer reader(gpointer unused) {
    (void)unused;
    char line[65536];
    while (fgets(line, sizeof line, stdin))
        g_async_queue_push(input, g_strdup(g_strchomp(line)));
    g_async_queue_push(input, g_strdup("EOF"));
    return NULL;
}
char *vdc_input(void) {
    if (!input) {
#ifdef G_OS_WIN32
        _setmode(0, _O_BINARY);
        _setmode(1, _O_BINARY);
#endif
        input = g_async_queue_new();
        g_thread_unref(g_thread_new("controls", reader, NULL));
    }
    return g_async_queue_try_pop(input);
}

static void quiet_log(DAVELoggingSeverity severity, const char *file, int line, const char *message) {
    (void)severity;
    (void)file;
    (void)line;
    (void)message;
}
gboolean vdc_init(void) {
    daveSetLogSinkCallback(quiet_log);
    if (sodium_init() < 0 || !gst_init_check(NULL, NULL, NULL))
        return FALSE;
#ifdef G_OS_WIN32
    // Native project libraries are staged in bin, separate from the system
    // plugin path. Load just the two matching codec plugins explicitly.
    const char *dir = g_getenv("VDC_CODEC_DIR");
    if (dir) {
        const char *names[] = {"libgstopus.dll", "libgstvpx.dll"};
        for (int i = 0; i < 2; i++) {
            char *path = g_build_filename(dir, names[i], NULL);
            GstPlugin *plugin = gst_plugin_load_file(path, NULL);
            g_free(path);
            if (!plugin)
                return FALSE;
            gst_object_unref(plugin);
        }
    }
#endif
    return TRUE;
}

void event(Call *c, const char *format, ...) {
    va_list args;
    va_start(args, format);
    g_queue_push_tail(&c->events, g_strdup_vprintf(format, args));
    va_end(args);
}
char *vdc_next(Call *c) { return g_queue_pop_head(&c->events); }

void pipeline_stop(GstElement **pipe) {
    if (*pipe) {
        gst_element_set_state(*pipe, GST_STATE_NULL);
        gst_clear_object(pipe);
    }
}
static GstElement *start(const char *desc, const char *device) {
    GError *error = NULL;
    GstElement *pipe = gst_parse_launch_full(desc, NULL, GST_PARSE_FLAG_FATAL_ERRORS, &error);
    if (error) {
        g_printerr("[media] %s\n", error->message);
        g_error_free(error);
        pipeline_stop(&pipe);
        return NULL;
    }
    if (!pipe)
        return NULL;
    if (device && *device) {
        GstElement *src = gst_bin_get_by_name(GST_BIN(pipe), "input");
        if (src) {
            g_object_set(src, "device", device, NULL);
            gst_object_unref(src);
        }
    }
    if (gst_element_set_state(pipe, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE)
        pipeline_stop(&pipe);
    return pipe;
}

static gboolean stopped(GstElement *pipe) {
    GstBus *bus = gst_element_get_bus(pipe);
    GstMessage *m = gst_bus_pop_filtered(bus, GST_MESSAGE_ERROR | GST_MESSAGE_EOS);
    gboolean done = m != NULL;
    if (m)
        gst_message_unref(m);
    gst_object_unref(bus);
    return done;
}
static GstSample *pull(GstElement *pipe, const char *name) {
    GstElement *sink = gst_bin_get_by_name(GST_BIN(pipe), name);
    GstSample *sample = gst_app_sink_try_pull_sample(GST_APP_SINK(sink), 0);
    gst_object_unref(sink);
    return sample;
}
static gboolean push(GstElement *pipe, const guint8 *header, const guint8 *data, gsize len) {
    GstElement *src = gst_bin_get_by_name(GST_BIN(pipe), "source");
    gsize offset = header ? 12 : 0;
    GstBuffer *buf = gst_buffer_new_allocate(NULL, offset + len, NULL);
    if (header)
        gst_buffer_fill(buf, 0, header, 12);
    else
        GST_BUFFER_DURATION(buf) = GST_SECOND / 30;
    gst_buffer_fill(buf, offset, data, len);
    GstFlowReturn result = gst_app_src_push_buffer(GST_APP_SRC(src), buf);
    gst_object_unref(src);
    return result == GST_FLOW_OK;
}

static void image(Call *c, GstElement *pipe, const char *name) {
    GstSample *sample = pull(pipe, name);
    if (!sample)
        return;
    GstBuffer *buf = gst_sample_get_buffer(sample);
    GstMapInfo map;
    if (gst_buffer_map(buf, &map, GST_MAP_READ)) {
        char *encoded = g_base64_encode(map.data, map.size);
        event(c, "%s %s", name, encoded);
        g_free(encoded);
        gst_buffer_unmap(buf, &map);
    }
    gst_sample_unref(sample);
}

void vdc_devices(Call *c) {
    GstDeviceMonitor *mon = gst_device_monitor_new();
    gst_device_monitor_set_show_all_devices(mon, TRUE);
    gst_device_monitor_add_filter(mon, "Audio/Source", NULL);
    if (gst_device_monitor_start(mon)) {
        GList *list = gst_device_monitor_get_devices(mon);
        for (GList *item = list; item; item = item->next) {
            GstElement *src = gst_device_create_element(item->data, NULL);
            if (!src)
                continue;
            GstElementFactory *f = gst_element_get_factory(src);
            if (f && !strcmp(GST_OBJECT_NAME(f), MIC)) {
                char *id = NULL, *name = gst_device_get_display_name(item->data);
                g_object_get(src, "device", &id, NULL);
                if (id && *id && !g_str_has_suffix(id, ".monitor")) {
                    char *encoded = g_base64_encode((guchar *)id, strlen(id));
                    event(c, "device %s %s", encoded, name);
                    g_free(encoded);
                }
                g_free(id);
                g_free(name);
            }
            gst_object_unref(src);
        }
        g_list_free_full(list, gst_object_unref);
        gst_device_monitor_stop(mon);
    }
    gst_object_unref(mon);
}

static void mute(Call *c) {
    pipeline_stop(&c->mic);
    if (c->speaking) {
        guint8 silence[] = {0xf8, 0xff, 0xfe};
        for (guint i = c->silence; i < 5; i++)
            transmit(c, FALSE, silence, 3, 0);
        event(c, "speaking 0");
    }
    c->speaking = FALSE;
    c->silence = 0;
}

void vdc_audio(Call *c, gboolean enabled, gboolean deaf, const char *device, int gain, gboolean test) {
    c->deaf = deaf;
    c->testing = test;
    if (deaf) {
        GHashTableIter it;
        gpointer p;
        g_hash_table_iter_init(&it, c->peers);
        while (g_hash_table_iter_next(&it, NULL, &p))
            pipeline_stop(&((Peer *)p)->play);
    }
    if (!enabled || deaf || g_strcmp0(c->device, device))
        mute(c);
    if (!enabled || deaf || (!test && !daveEncryptorHasKeyRatchet(c->encoder)))
        return;
    if (!c->mic) {
        g_free(c->device);
        c->device = g_strdup(device);
        const char *src = g_getenv("VDC_TEST_TONE") ? "audiotestsrc is-live=true" : MIC;
        char *desc = g_strconcat(src,
                                 " name=input ! audioconvert ! audioresample ! "
                                 "audio/x-raw,format=S16LE,rate=48000,channels=1 ! volume name=gain ! "
                                 "level interval=100000000 post-messages=true ! opusenc "
                                 "audio-type=voice bitrate=64000 frame-size=20 ! "
                                 "appsink name=frames sync=false max-buffers=8 drop=true",
                                 NULL);
        c->mic = start(desc, device);
        g_free(desc);
        if (!c->mic) {
            event(c, "failed mic");
            return;
        }
        c->level_at = c->rate_at = g_get_monotonic_time();
        c->last_sent = c->sent;
    }
    GstElement *volume = gst_bin_get_by_name(GST_BIN(c->mic), "gain");
    g_object_set(volume, "volume", CLAMP(gain, 1, 400) / 100.0, NULL);
    gst_object_unref(volume);
}

static int level(const GstStructure *s, const char *key) {
    const GValue *v = gst_structure_get_value(s, key);
    if (!v || !G_VALUE_HOLDS_BOXED(v))
        return -100;
    const GValueArray *array = g_value_get_boxed(v);
    if (!array || !array->n_values)
        return -100;
    double value = g_value_get_double(array->values);
    return isfinite(value) ? (int)round(CLAMP(value, -100, 0)) : -100;
}

static void microphone(Call *c, gint64 now) {
    GstBus *bus = gst_element_get_bus(c->mic);
    GstMessage *m;
    gboolean failed = FALSE;
    while ((m = gst_bus_pop(bus))) {
        if (GST_MESSAGE_TYPE(m) == GST_MESSAGE_ERROR || GST_MESSAGE_TYPE(m) == GST_MESSAGE_EOS)
            failed = TRUE;
        const GstStructure *s = gst_message_get_structure(m);
        if (s && gst_structure_has_name(s, "level")) {
            c->level_at = now;
            if (now - c->rate_at >= 500000) {
                c->rate = (guint)round((c->sent - c->last_sent) * 1000000.0 / (now - c->rate_at));
                c->last_sent = c->sent;
                c->rate_at = now;
            }
            event(c, "mic %d %d %u %u", level(s, "peak"), level(s, "rms"), c->sent, c->rate);
        }
        gst_message_unref(m);
    }
    gst_object_unref(bus);
    if (failed || now - c->level_at > 3000000) {
        mute(c);
        event(c, "failed mic");
        return;
    }
    GstSample *sample;
    while ((sample = pull(c->mic, "frames"))) {
        GstBuffer *buf = gst_sample_get_buffer(sample);
        GstMapInfo map;
        if (!c->testing && gst_buffer_map(buf, &map, GST_MAP_READ)) {
            gboolean quiet = map.size == 3 && (map.data[0] == 0xf8 || map.data[0] == 0xfc) &&
                             map.data[1] == 255 && map.data[2] == 254;
            if (!quiet && !c->speaking) {
                c->speaking = TRUE;
                event(c, "speaking 1");
            }
            if (c->speaking) {
                transmit(c, FALSE, map.data, map.size, 0);
                c->silence = quiet ? c->silence + 1 : 0;
                if (c->silence >= 5) {
                    event(c, "speaking 0");
                    c->speaking = FALSE;
                }
            } else
                c->audio_clock += 960;
            gst_buffer_unmap(buf, &map);
        }
        gst_sample_unref(sample);
    }
}

static guint8 *decrypt(Peer *p, gboolean video, const guint8 *data, gsize n, size_t *written) {
    DAVEMediaType type = video ? DAVE_MEDIA_TYPE_VIDEO : DAVE_MEDIA_TYPE_AUDIO;
    size_t cap = daveDecryptorGetMaxPlaintextByteSize(p->decryptor, type, n);
    guint8 *clear = g_malloc(cap);
    if (daveDecryptorDecrypt(p->decryptor, type, data, n, clear, cap, written) != 0 || !*written) {
        g_free(clear);
        return NULL;
    }
    return clear;
}
void audio_packet(Call *c, Peer *p, guint8 *buf, guint8 *data, int n) {
    size_t size = 0;
    guint8 *clear = decrypt(p, FALSE, data, n, &size);
    if (!clear) {
        c->dropped++;
        return;
    }
    c->decrypted++;
    if (!p->play) {
        char *desc = g_strconcat(
            "appsrc name=source is-live=true do-timestamp=true format=time "
            "caps=application/x-rtp,media=audio,clock-rate=48000,encoding-name=OPUS,payload=120 "
            "! rtpjitterbuffer latency=80 drop-on-latency=true ! rtpopusdepay ! opusdec plc=true "
            "! audioconvert ! audioresample ! ",
            g_getenv("VDC_TEST_TONE") ? "fakesink" : SPEAKER, NULL);
        p->play = start(desc, NULL);
        g_free(desc);
    }
    buf[0] = 0x80;
    if (p->play && !stopped(p->play) && push(p->play, buf, clear, size))
        c->played++;
    else {
        pipeline_stop(&p->play);
        c->deaf = TRUE;
        event(c, "warning Audio output unavailable");
    }
    g_free(clear);
}

void keyframe(Call *c) {
    gint64 now = g_get_monotonic_time();
    if (!c->capture || now - c->key_at < 300000)
        return;
    c->key_at = now;
    GstElement *encoder = gst_bin_get_by_name(GST_BIN(c->capture), "encoder");
    GstPad *src = gst_element_get_static_pad(encoder, "src");
    gst_pad_send_event(src, gst_video_event_new_upstream_force_key_unit(GST_CLOCK_TIME_NONE, TRUE, 0));
    gst_object_unref(src);
    gst_object_unref(encoder);
}

void vdc_camera(Call *c, const char *device) {
    pipeline_stop(&c->capture);
    if (c->streaming)
        event(c, "video 0");
    c->streaming = FALSE;
    if (!device || !*device)
        return;
    char *source = NULL;
    gboolean screen = !strcmp(device, "screen");
    if (screen)
        source = g_strdup(c->screen);
    else if (!strcmp(device, "test") && g_getenv("VDC_TEST_TONE"))
        source = g_strdup("videotestsrc is-live=true pattern=ball");
#ifdef G_OS_WIN32
    else
        source = g_strdup("ksvideosrc ! video/x-raw;image/jpeg ! decodebin");
#else
    else if (g_regex_match_simple("^/dev/video[0-9]+$", device, 0, 0))
        source = g_strdup_printf(
            "v4l2src device=%s do-timestamp=true ! video/x-raw;image/jpeg ! decodebin", device);
#endif
    if (!source) {
        event(c, "failed camera");
        return;
    }
    char *desc = g_strdup_printf(
        "%s ! videoconvert ! videoscale ! videorate ! "
        "video/x-raw,format=I420,width=%d,height=%d,framerate=30/1 ! tee name=t "
        "t. ! queue leaky=downstream max-size-buffers=2 ! vp8enc name=encoder deadline=1 cpu-used=8 "
        "threads=2 target-bitrate=1200000 end-usage=cbr error-resilient=default keyframe-max-dist=24 ! "
        "appsink name=frames sync=false max-buffers=2 drop=false "
        "t. ! queue leaky=downstream max-size-buffers=1 ! videorate drop-only=true ! "
        "videoscale ! video/x-raw,width=240,height=135,framerate=8/1 ! jpegenc quality=75 ! "
        "appsink name=preview sync=false max-buffers=1 drop=true",
        source, screen ? 1280 : 640, screen ? 720 : 480);
    g_free(source);
    c->capture = start(desc, NULL);
    g_free(desc);
    c->video_start = g_get_monotonic_time();
    if (!c->capture)
        event(c, "failed camera");
}

static void capture(Call *c, gint64 now) {
    if (stopped(c->capture) || now - c->video_start > 8000000) {
        vdc_camera(c, "");
        event(c, "failed camera");
        return;
    }
    image(c, c->capture, "preview");
    GstSample *sample = pull(c->capture, "frames");
    if (!sample)
        return;
    c->video_start = now;
    GstBuffer *buf = gst_sample_get_buffer(sample);
    GstMapInfo map;
    if (c->connected && daveEncryptorHasKeyRatchet(c->encoder) &&
        gst_buffer_map(buf, &map, GST_MAP_READ)) {
        if (!c->streaming && map.size && !(map.data[0] & 1)) {
            c->streaming = TRUE;
            event(c, "video 1");
        }
        if (c->streaming)
            transmit(c, TRUE, map.data, map.size, now * 9 / 100);
        gst_buffer_unmap(buf, &map);
    }
    gst_sample_unref(sample);
}

void close_video(Call *c) {
    pipeline_stop(&c->assemble);
    pipeline_stop(&c->decoder);
    c->video_pt = 0;
}

void vdc_watch(Call *c, const char *uid, guint ssrc, guint repair) {
    if (ssrc != c->target || g_strcmp0(uid, c->viewer))
        close_video(c);
    g_free(c->viewer);
    c->viewer = g_strdup(uid);
    c->target = ssrc;
    c->target_rtx = repair;
    request_frame(c);
}

gboolean vdc_h264(void) {
    GstElementFactory *decoder = gst_element_factory_find("avdec_h264");
    GstElementFactory *parser = gst_element_factory_find("h264parse");
    gboolean available = decoder && parser;
    gst_clear_object(&decoder);
    gst_clear_object(&parser);
    return available;
}

static void video_error(Call *c) {
    close_video(c);
    c->target = 0;
    event(c, "decoder");
}

void video_packet(Call *c, guint pt, guint8 *packet, guint8 *payload, int len) {
    gboolean repair = pt == VP8 + 1 || pt == H264 + 1;
    if (repair) {
        if (len <= 2 || !c->assemble)
            return;
        pt--;
    }
    if (pt != VP8 && pt != H264)
        return;
    if (c->video_pt != pt) {
        if (repair)
            return;
        close_video(c);
        c->video_pt = pt;
        char *desc = g_strdup_printf(
            "appsrc name=source is-live=true do-timestamp=true format=time "
            "max-buffers=512 leaky-type=downstream "
            "caps=application/x-rtp,media=video,clock-rate=90000,encoding-name=%s,payload=%u "
            "! rtpjitterbuffer latency=90 do-lost=true ! %s ! appsink name=encoded sync=false "
            "max-buffers=24 drop=true",
            pt == VP8 ? "VP8" : "H264", pt,
            pt == VP8 ? "rtpvp8depay wait-for-keyframe=true"
                      : "rtph264depay wait-for-keyframe=true ! "
                        "video/x-h264,stream-format=byte-stream,alignment=au");
        c->assemble = start(desc, NULL);
        g_free(desc);
        desc = g_strconcat(
            "appsrc name=source is-live=true do-timestamp=true format=time max-buffers=24 "
            "leaky-type=downstream caps=",
            pt == VP8 ? "video/x-vp8,framerate=30/1 ! vp8dec threads=2"
                      : "video/x-h264,stream-format=byte-stream,alignment=au,framerate=30/1 ! h264parse "
                        "! avdec_h264 max-threads=2",
            " ! videorate drop-only=true max-rate=15 ! videoscale ! videoconvert ! "
            "video/x-raw,format=I420,width=960,height=540,pixel-aspect-ratio=1/1 ! jpegenc quality=82 ! "
            "appsink name=frame sync=false max-buffers=1 drop=true",
            NULL);
        c->decoder = start(desc, NULL);
        g_free(desc);
        if (!c->assemble || !c->decoder) {
            video_error(c);
            return;
        }
    }
    packet[0] = 0x80;
    packet[1] = (packet[1] & 128) | pt;
    GST_WRITE_UINT32_BE(packet + 8, c->target);
    if (repair) {
        memcpy(packet + 2, payload, 2);
        payload += 2;
        len -= 2;
    }
    if (!push(c->assemble, packet, payload, len))
        video_error(c);
}

static void display(Call *c) {
    if (stopped(c->assemble) || stopped(c->decoder)) {
        video_error(c);
        return;
    }
    GstSample *sample;
    Peer *p = g_hash_table_lookup(c->peers, c->viewer);
    while ((sample = pull(c->assemble, "encoded"))) {
        GstBuffer *buf = gst_sample_get_buffer(sample);
        GstMapInfo map;
        if (p && gst_buffer_map(buf, &map, GST_MAP_READ)) {
            size_t n = 0;
            guint8 *data = decrypt(p, TRUE, map.data, map.size, &n);
            if (data) {
                push(c->decoder, NULL, data, n);
                g_free(data);
                c->refresh_at = g_get_monotonic_time() + 2000000;
            }
            gst_buffer_unmap(buf, &map);
        }
        gst_sample_unref(sample);
    }
    image(c, c->decoder, "frame");
}

void vdc_tick(Call *c) {
    transport_tick(c);
    gint64 now = g_get_monotonic_time();
    if (c->mic)
        microphone(c, now);
    if (c->capture)
        capture(c, now);
    if (c->assemble)
        display(c);
}

char *vdc_stats(Call *c) {
    return g_strdup_printf("incoming=%u decrypted=%u playback=%u outgoing=%u dropped=%u", c->received,
                           c->decrypted, c->played, c->sent, c->dropped);
}

#ifndef G_OS_WIN32
typedef struct {
    Call *call;
    XdpPortal *portal;
    XdpSession *session;
    GCancellable *cancel;
    gboolean pending;
    int fd;
} Selection;

static void release_selection(Selection *s) {
    if (s->session) {
        g_signal_handlers_disconnect_by_data(s->session, s);
        xdp_session_close(s->session);
        g_object_unref(s->session);
    }
    if (s->fd >= 0)
        close(s->fd);
    g_object_unref(s->portal);
    g_object_unref(s->cancel);
    g_free(s);
}
static void closed(XdpSession *session, Selection *s) {
    (void)session;
    if (s->call)
        event(s->call, "error Screen sharing stopped");
}
static void selected(GObject *sender, GAsyncResult *result, gpointer data) {
    Selection *s = data;
    gboolean ok = xdp_session_start_finish(XDP_SESSION(sender), result, NULL);
    s->pending = FALSE;
    if (!s->call) {
        release_selection(s);
        return;
    }
    GVariant *streams = ok ? xdp_session_get_streams(s->session) : NULL;
    if (!streams || !g_variant_n_children(streams) ||
        (s->fd = xdp_session_open_pipewire_remote(s->session)) < 0) {
        event(s->call, "error Screen selection cancelled or unavailable");
        return;
    }
    guint32 id;
    g_variant_get_child(streams, 0, "(u@a{sv})", &id, NULL);
    s->call->screen = g_strdup_printf(
        "pipewiresrc fd=%d path=%u do-timestamp=true always-copy=true keepalive-time=100", s->fd, id);
    g_signal_connect(s->session, "closed", G_CALLBACK(closed), s);
    event(s->call, "selected");
}
static void created(GObject *sender, GAsyncResult *result, gpointer data) {
    Selection *s = data;
    s->session = xdp_portal_create_screencast_session_finish(XDP_PORTAL(sender), result, NULL);
    if (!s->call) {
        release_selection(s);
        return;
    }
    if (!s->session) {
        s->pending = FALSE;
        event(s->call, "error Could not open the desktop picker");
        return;
    }
    xdp_session_start(s->session, NULL, s->cancel, selected, s);
}
#endif

void vdc_select_screen(Call *c) {
#ifdef G_OS_WIN32
    c->screen = g_strdup("d3d11screencapturesrc show-cursor=true ! d3d11download ! video/x-raw");
    event(c, "selected");
#else
    if (!g_getenv("WAYLAND_DISPLAY") && g_strcmp0(g_getenv("XDG_SESSION_TYPE"), "wayland")) {
        if (!g_getenv("DISPLAY")) {
            event(c, "error No desktop display found");
            return;
        }
        c->screen = g_strdup("ximagesrc use-damage=false show-pointer=true");
        event(c, "selected");
        return;
    }
    Selection *s = g_new0(Selection, 1);
    s->call = c;
    s->fd = -1;
    s->pending = TRUE;
    s->portal = xdp_portal_new();
    s->cancel = g_cancellable_new();
    c->portal = s;
    xdp_portal_create_screencast_session(s->portal, XDP_OUTPUT_MONITOR | XDP_OUTPUT_WINDOW,
                                         XDP_SCREENCAST_FLAG_NONE, XDP_CURSOR_MODE_EMBEDDED,
                                         XDP_PERSIST_MODE_NONE, NULL, s->cancel, created, s);
#endif
}

void media_stop(Call *c) {
    pipeline_stop(&c->capture);
    pipeline_stop(&c->mic);
    close_video(c);
#ifndef G_OS_WIN32
    Selection *s = c->portal;
    if (s) {
        s->call = NULL;
        if (!s->pending)
            release_selection(s);
        else
            g_cancellable_cancel(s->cancel);
    }
#endif
    g_free(c->screen);
    g_free(c->device);
}
