#pragma once
#include <dave/dave.h>
#include <gio/gio.h>
#include <gst/app/gstappsink.h>
#include <gst/app/gstappsrc.h>
#include <gst/gst.h>
#include <sodium.h>
#include <stdint.h>
#include <string.h>

enum { OPUS = 120, VP8 = 101, RTX = 102, H264 = 103 };
typedef struct {
    char *uid;
    DAVEDecryptorHandle decryptor;
    GstElement *play;
} Peer;
typedef struct {
    guint16 seq;
    guint32 timestamp;
    gint64 sent;
    gboolean marker;
    GBytes *payload;
} Recent;
typedef struct {
    GSocket *socket;
    guint32 audio, video, repair, target, target_rtx, audio_clock, nonce;
    guint16 sequence[128], picture;
    unsigned char key[32];
    gboolean connected, discovered, speaking, streaming, deaf, testing;
    gint64 discover_at, keepalive_at, refresh_at, key_at;
    guint attempts, keepalive, silence;
    Recent recent[256];
    DAVESessionHandle mls;
    DAVEEncryptorHandle encoder;
    GHashTable *peers, *speakers;
    GBytes *external;
    char *self, *viewer, *screen, *device;
    GstElement *capture, *mic, *assemble, *decoder;
    guint video_pt;
    gint64 video_start, level_at, rate_at;
    guint rate, sent, last_sent, received, decrypted, played, dropped;
    GQueue events;
    gpointer portal;
} Call;
void event(Call *c, const char *format, ...) G_GNUC_PRINTF(2, 3);
void pipeline_stop(GstElement **pipe);
void close_video(Call *c);
void video_packet(Call *c, guint pt, guint8 *packet, guint8 *payload, int len);
void audio_packet(Call *c, Peer *peer, guint8 *packet, guint8 *frame, int len);
void media_stop(Call *c);
void transport_tick(Call *c);
void transmit(Call *c, gboolean video, guint8 *frame, size_t len, guint32 stamp);
void request_frame(Call *c);
void keyframe(Call *c);
void vdc_free(Call *c);
Call *vdc_create(void);
