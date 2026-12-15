// The SQGI worker owns signalling. All native handles are confined to that
// worker's main context. DAVE protects whole encoded frames before RTP splitting.
#include "media.h"

static void free_peer(gpointer data) {
    Peer *p = data;
    pipeline_stop(&p->play);
    daveDecryptorDestroy(p->decryptor);
    g_free(p->uid);
    g_free(p);
}

Call *vdc_create(void) {
    Call *c = g_new0(Call, 1);
    c->peers = g_hash_table_new_full(g_str_hash, g_str_equal, NULL, free_peer);
    c->speakers = g_hash_table_new(g_direct_hash, g_direct_equal);
    c->mls = daveSessionCreate(NULL, "", NULL, NULL);
    c->encoder = daveEncryptorCreate();
    randombytes_buf(c->sequence, sizeof c->sequence);
    c->audio_clock = randombytes_random();
    c->picture = randombytes_random();
    return c;
}

void vdc_free(Call *c) {
    media_stop(c);
    g_clear_object(&c->socket);
    g_hash_table_destroy(c->speakers);
    g_hash_table_destroy(c->peers);
    for (int i = 0; i < 256; i++)
        g_clear_pointer(&c->recent[i].payload, g_bytes_unref);
    g_clear_pointer(&c->external, g_bytes_unref);
    daveEncryptorDestroy(c->encoder);
    daveSessionDestroy(c->mls);
    g_queue_clear_full(&c->events, g_free);
    g_free(c->self);
    g_free(c->viewer);
    sodium_memzero(c->key, sizeof c->key);
    g_free(c);
}

void vdc_member(Call *c, const char *uid, guint ssrc, gboolean joined) {
    Peer *p = g_hash_table_lookup(c->peers, uid);
    if (!joined) {
        if (!p)
            return;
        GHashTableIter it;
        gpointer val;
        g_hash_table_iter_init(&it, c->speakers);
        while (g_hash_table_iter_next(&it, NULL, &val))
            if (val == p)
                g_hash_table_iter_remove(&it);
        daveSessionRemoveRecognizedUser(c->mls, uid);
        g_hash_table_remove(c->peers, uid);
        return;
    }
    if (!p) {
        p = g_new0(Peer, 1);
        p->uid = g_strdup(uid);
        p->decryptor = daveDecryptorCreate();
        g_hash_table_insert(c->peers, p->uid, p);
        daveSessionAddRecognizedUser(c->mls, uid);
    }
    if (ssrc)
        g_hash_table_insert(c->speakers, GUINT_TO_POINTER(ssrc), p);
}

static GBytes *outbound(guint8 op, guint8 *data, size_t n) {
    if (!data || !n)
        return NULL;
    guint8 *buf = g_malloc(n + 1);
    buf[0] = op;
    memcpy(buf + 1, data, n);
    daveFree(data);
    return g_bytes_new_take(buf, n + 1);
}

static void external_sender(Call *c) {
    if (!c->external || !c->self)
        return;
    gsize n;
    const guint8 *body = g_bytes_get_data(c->external, &n);
    daveSessionSetExternalSender(c->mls, body, n);
}

guint vdc_protocol(void) { return daveMaxSupportedProtocolVersion(); }

GBytes *vdc_start(Call *c, const char *uid, const char *group, guint version) {
    if (!version || version > vdc_protocol())
        return NULL;
    g_free(c->self);
    c->self = g_strdup(uid);
    daveSessionInit(c->mls, version, g_ascii_strtoull(group, NULL, 10), uid);
    external_sender(c);
    guint8 *buf = NULL;
    size_t n = 0;
    daveSessionGetMarshalledKeyPackage(c->mls, &buf, &n);
    return outbound(26, buf, n);
}

GBytes *vdc_mls(Call *c, guint op, GBytes *bytes) {
    gsize n;
    const guint8 *body = g_bytes_get_data(bytes, &n);
    if (!n)
        return NULL;
    if (op == 25) {
        g_clear_pointer(&c->external, g_bytes_unref);
        c->external = g_bytes_ref(bytes);
        external_sender(c);
    } else if (op == 27 && c->self) {
        guint8 *buf = NULL;
        size_t len = 0;
        daveSessionProcessProposals(c->mls, body, n, &buf, &len);
        return outbound(28, buf, len);
    }
    return NULL;
}

int vdc_commit(Call *c, guint op, GBytes *bytes) {
    gsize n;
    const guint8 *body = g_bytes_get_data(bytes, &n);
    if (!n || !c->self)
        return -1;
    if (op == 29) {
        DAVECommitResultHandle result = daveSessionProcessCommit(c->mls, body, n);
        if (!result)
            return -1;
        int status = daveCommitResultIsIgnored(result) ? 0 : daveCommitResultIsFailed(result) ? -1 : 1;
        daveCommitResultDestroy(result);
        return status;
    }
    DAVEWelcomeResultHandle result = daveSessionProcessWelcome(c->mls, body, n);
    if (!result)
        return -1;
    daveWelcomeResultDestroy(result);
    return 1;
}

gboolean vdc_transition(Call *c) {
    if (!c->self)
        return FALSE;
    DAVEKeyRatchetHandle own = daveSessionGetKeyRatchet(c->mls, c->self);
    if (!own)
        return FALSE;
    daveEncryptorSetKeyRatchet(c->encoder, own);
    daveKeyRatchetDestroy(own);
    GHashTableIter iter;
    gpointer value;
    g_hash_table_iter_init(&iter, c->peers);
    while (g_hash_table_iter_next(&iter, NULL, &value)) {
        Peer *p = value;
        DAVEKeyRatchetHandle key = daveSessionGetKeyRatchet(c->mls, p->uid);
        if (key) {
            daveDecryptorTransitionToKeyRatchet(p->decryptor, key);
            daveKeyRatchetDestroy(key);
        }
    }
    return daveEncryptorHasKeyRatchet(c->encoder);
}

gboolean vdc_open(Call *c, const char *ip, guint port, guint audio, guint video, guint repair) {
    if (c->socket || !port || port > 65535)
        return FALSE;
    GInetAddress *address = g_inet_address_new_from_string(ip);
    if (!address)
        return FALSE;
    GSocketAddress *dest = g_inet_socket_address_new(address, port);
    c->socket = g_socket_new(g_inet_address_get_family(address), G_SOCKET_TYPE_DATAGRAM,
                             G_SOCKET_PROTOCOL_UDP, NULL);
    g_object_unref(address);
    gboolean ok = c->socket && g_socket_connect(c->socket, dest, NULL, NULL);
    g_object_unref(dest);
    if (!ok)
        return FALSE;
    g_socket_set_blocking(c->socket, FALSE);
    c->audio = audio;
    c->video = video;
    c->repair = repair;
    daveEncryptorAssignSsrcToCodec(c->encoder, audio, DAVE_CODEC_OPUS);
    daveEncryptorAssignSsrcToCodec(c->encoder, video, DAVE_CODEC_VP8);
    return TRUE;
}

gboolean vdc_key(Call *c, GBytes *key) {
    if (!c->discovered || c->connected || g_bytes_get_size(key) != 32)
        return FALSE;
    memcpy(c->key, g_bytes_get_data(key, NULL), 32);
    c->connected = TRUE;
    return TRUE;
}

static gboolean send_udp(Call *c, const guint8 *buf, gsize n) {
    return g_socket_send(c->socket, (const char *)buf, n, NULL, NULL) == (gssize)n;
}

static gboolean seal(Call *c, guint8 *packet, int header, int n) {
    if (!c->connected || c->nonce == G_MAXUINT32)
        return FALSE;
    guint8 nonce[24] = {0};
    GST_WRITE_UINT32_BE(nonce, c->nonce);
    c->nonce++;
    unsigned long long written = 0;
    if (crypto_aead_xchacha20poly1305_ietf_encrypt(packet + header, &written, packet + header, n, packet,
                                                   header, NULL, nonce, c->key))
        return FALSE;
    memcpy(packet + header + written, nonce, 4);
    return send_udp(c, packet, header + written + 4);
}

void request_frame(Call *c) {
    if (!c->target || !c->connected)
        return;
    guint8 packet[32] = {0x81, 206, 0, 2};
    GST_WRITE_UINT32_BE(packet + 4, c->audio);
    GST_WRITE_UINT32_BE(packet + 8, c->target);
    seal(c, packet, 8, 4);
    c->refresh_at = g_get_monotonic_time() + 2000000;
}

static gboolean packet(Call *c, int pt, guint32 stamp, const guint8 *data, gsize n, gboolean last) {
    guint8 buf[4096];
    if (n > sizeof buf - 48)
        return FALSE;
    guint16 seq = c->sequence[pt]++;
    buf[0] = pt == OPUS ? 0x80 : 0x90;
    buf[1] = pt | (last ? 0x80 : 0);
    GST_WRITE_UINT16_BE(buf + 2, seq);
    GST_WRITE_UINT32_BE(buf + 4, stamp);
    GST_WRITE_UINT32_BE(buf + 8, (pt == OPUS ? c->audio : pt == RTX ? c->repair : c->video));
    if (pt == OPUS) {
        memcpy(buf + 12, data, n);
        return seal(c, buf, 12, n);
    }
    if (pt == VP8 && c->repair) {
        Recent *r = &c->recent[seq % 256];
        g_clear_pointer(&r->payload, g_bytes_unref);
        *r = (Recent){seq, stamp, g_get_monotonic_time(), last, g_bytes_new(data, n)};
    }
    const guint8 ext[] = {0xbe, 0xde, 0, 2, 0x62, 0, 0, 15, pt == RTX ? 0xc2 : 0xb2, '1', '0', '0'};
    memcpy(buf + 12, ext, sizeof ext);
    memcpy(buf + 24, data, n);
    return seal(c, buf, 16, n + 8);
}

void transmit(Call *c, gboolean video, guint8 *frame, size_t n, guint32 stamp) {
    if (!c->connected || !daveEncryptorHasKeyRatchet(c->encoder))
        return;
    DAVEMediaType type = video ? DAVE_MEDIA_TYPE_VIDEO : DAVE_MEDIA_TYPE_AUDIO;
    size_t cap = daveEncryptorGetMaxCiphertextByteSize(c->encoder, type, n), len = 0;
    guint8 *data = g_malloc(cap);
    if (daveEncryptorEncrypt(c->encoder, type, video ? c->video : c->audio, frame, n, data, cap, &len) ==
            0 &&
        len) {
        if (video) {
            c->picture = (c->picture + 1) & 32767;
            for (size_t pos = 0; pos < len; pos += 1120) {
                if (pos && pos % 3360 == 0)
                    g_usleep(1000);
                guint8 chunk[1124] = {pos ? 0x80 : 0x90, 0x80};
                GST_WRITE_UINT16_BE(chunk + 2, (0x8000 | c->picture));
                size_t count = MIN(1120, len - pos);
                memcpy(chunk + 4, data + pos, count);
                packet(c, VP8, stamp, chunk, count + 4, pos + count == len);
            }
        } else {
            if (packet(c, OPUS, c->audio_clock, data, len, FALSE))
                c->sent++;
            c->audio_clock += 960;
        }
    }
    g_free(data);
}

static void feedback(Call *c, guint8 *buf, guint8 *data, int n) {
    if (!c->streaming || n < 4)
        return;
    guint32 stream = GST_READ_UINT32_BE(data);
    if (stream && stream != c->video)
        return;
    guint fmt = buf[0] & 31;
    if (buf[1] == 206 && (fmt == 1 || fmt == 4))
        keyframe(c);
    if (buf[1] != 205 || fmt != 1)
        return;
    for (int i = 4; i + 4 <= n && i < 36; i += 4) {
        guint16 seq = GST_READ_UINT16_BE(data + i), mask = GST_READ_UINT16_BE(data + i + 2);
        for (int j = 0; j <= 16; j++, seq++) {
            if (j && !(mask & (1 << (j - 1))))
                continue;
            Recent *r = &c->recent[seq % 256];
            if (r->seq != seq || !r->payload || g_get_monotonic_time() - r->sent > 1000000) {
                keyframe(c);
                continue;
            }
            guint8 tmp[1126];
            gsize len;
            const void *payload = g_bytes_get_data(r->payload, &len);
            GST_WRITE_UINT16_BE(tmp, seq);
            memcpy(tmp + 2, payload, len);
            packet(c, RTX, r->timestamp, tmp, len + 2, r->marker);
        }
    }
}

static void receive(Call *c, guint8 *buf, int n) {
    if (!c->connected || n < 32 || buf[0] >> 6 != 2)
        return;
    gboolean control = buf[1] == 205 || buf[1] == 206;
    int header = control ? 8 : 12 + 4 * (buf[0] & 15) + ((buf[0] & 16) ? 4 : 0);
    if (header + 20 >= n)
        return;
    guint8 nonce[24] = {0};
    memcpy(nonce, buf + n - 4, 4);
    guint8 *data = buf + header;
    unsigned long long len = 0;
    if (crypto_aead_xchacha20poly1305_ietf_decrypt(data, &len, NULL, data, n - header - 4, buf, header,
                                                   nonce, c->key)) {
        c->dropped++;
        return;
    }
    if (control) {
        feedback(c, buf, data, len);
        return;
    }
    if (buf[0] & 16) {
        guint skip = 4 * GST_READ_UINT16_BE(buf + header - 2);
        if (skip >= len)
            return;
        data += skip;
        len -= skip;
    }
    if (buf[0] & 32) {
        if (!len || data[len - 1] >= len)
            return;
        len -= data[len - 1];
    }
    guint32 ssrc = GST_READ_UINT32_BE(buf + 8);
    guint pt = buf[1] & 127;
    if (pt == OPUS) {
        c->received++;
        Peer *p = g_hash_table_lookup(c->speakers, GUINT_TO_POINTER(ssrc));
        if (c->deaf || !p || (len == 3 && !memcmp(data, "\xf8\xff\xfe", 3)))
            return;
        audio_packet(c, p, buf, data, len);
    } else if (c->target && (ssrc == c->target || (c->target_rtx && ssrc == c->target_rtx)))
        video_packet(c, pt, buf, data, len);
}

void transport_tick(Call *c) {
    if (!c->socket)
        return;
    gint64 now = g_get_monotonic_time();
    if (!c->discovered && now >= c->discover_at) {
        if (c->attempts++ >= 3) {
            event(c, "error Voice UDP discovery timed out");
            return;
        }
        guint8 query[74] = {0, 1, 0, 70};
        GST_WRITE_UINT32_BE(query + 4, c->audio);
        send_udp(c, query, sizeof query);
        c->discover_at = now + 2000000;
    }
    if (c->connected && now >= c->keepalive_at) {
        guint8 ping[8] = {0x13, 0x37, 0xca, 0xfe};
        GST_WRITE_UINT32_BE(ping + 4, c->keepalive);
        c->keepalive++;
        send_udp(c, ping, 8);
        c->keepalive_at = now + 5000000;
    }
    if (c->target && now >= c->refresh_at)
        request_frame(c);
    for (int i = 0; i < 128; i++) {
        guint8 buf[65536];
        int n = g_socket_receive(c->socket, (char *)buf, sizeof buf, NULL, NULL);
        if (n <= 0)
            break;
        if (!c->discovered && n == 74 && GST_READ_UINT32_BE(buf) == 0x20046 &&
            GST_READ_UINT32_BE(buf + 4) == c->audio && memchr(buf + 8, 0, 64) &&
            g_hostname_is_ip_address((char *)buf + 8)) {
            c->discovered = TRUE;
            event(c, "address %s %d", (char *)buf + 8, GST_READ_UINT16_BE(buf + 72));
        } else
            receive(c, buf, n);
    }
}
