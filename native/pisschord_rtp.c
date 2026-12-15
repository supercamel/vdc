/*
 * native/pisschord_rtp.c — Discord Voice/Video UDP IP Discovery & AEAD-AES256-GCM-RTPSIZE RTP Bridge
 *
 * Usage:
 *   pisschord-rtp <remote_ip> <remote_port> <ssrc>
 *
 * Protocol over stdin/stdout (line-based JSON-friendly commands):
 *   1. Immediately opens a UDP socket, performs Discord 74-byte IP Discovery with remote_ip:remote_port,
 *      opens a local UDP listener on 127.0.0.1:0 (for GStreamer udpsink), and prints:
 *        READY <external_ip> <external_port> <local_rtp_port>
 *   2. Reads commands on stdin:
 *        KEY <64-hex-chars-secret-key> <audio_ssrc> <video_ssrc>
 *        QUIT
 *   3. Encrypts every RTP packet received on 127.0.0.1:<local_rtp_port> using Discord's
 *      aead_aes256_gcm_rtpsize format and forwards it to <remote_ip>:<remote_port>.
 */

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <openssl/evp.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static int hex_to_bytes(const char *hex, uint8_t *out, size_t max_len) {
    size_t len = strlen(hex);
    if (len != max_len * 2) return -1;
    for (size_t i = 0; i < max_len; i++) {
        unsigned int byte = 0;
        if (sscanf(hex + i * 2, "%2x", &byte) != 1) return -1;
        out[i] = (uint8_t)byte;
    }
    return 0;
}

static int perform_ip_discovery(int sock, struct sockaddr_in *remote, uint32_t ssrc,
                                char *ext_ip_out, size_t ext_ip_len, uint16_t *ext_port_out) {
    uint8_t req[74];
    memset(req, 0, sizeof(req));
    req[0] = 0x00; req[1] = 0x01; // Type: Request (1)
    req[2] = 0x00; req[3] = 0x46; // Length: 70
    uint32_t ssrc_be = htonl(ssrc);
    memcpy(req + 4, &ssrc_be, 4);

    if (sendto(sock, req, sizeof(req), 0, (struct sockaddr *)remote, sizeof(*remote)) < 0) {
        return -1;
    }

    struct pollfd pfd;
    pfd.fd = sock;
    pfd.events = POLLIN;
    int pr = poll(&pfd, 1, 5000);
    if (pr <= 0) return -1;

    uint8_t resp[128];
    ssize_t n = recvfrom(sock, resp, sizeof(resp), 0, NULL, NULL);
    if (n < 74) return -1;

    // External IP is null-terminated ASCII at bytes 8..71, port is big-endian uint16 at 72..73
    size_t copy_len = ext_ip_len - 1;
    if (copy_len > 64) copy_len = 64;
    memcpy(ext_ip_out, resp + 8, copy_len);
    ext_ip_out[copy_len] = '\0';
    *ext_port_out = ((uint16_t)resp[72] << 8) | (uint16_t)resp[73];
    return 0;
}

// Compute unencrypted RTP header length per Discord aead_aes256_gcm_rtpsize spec:
// Fixed 12 bytes + 4*CC + (4 bytes extension profile/len if X bit set)
static size_t rtp_aad_length(const uint8_t *pkt, size_t len) {
    if (len < 12) return 0;
    uint8_t cc = pkt[0] & 0x0F;
    uint8_t x = (pkt[0] >> 4) & 0x01;
    size_t hdr = 12 + (size_t)cc * 4;
    if (x) {
        hdr += 4; // RFC 3550 extension profile (2B) + length (2B) stay unencrypted in AAD
    }
    if (hdr > len) return 0;
    return hdr;
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "Usage: %s <remote_ip> <remote_port> <ssrc>\n", argv[0]);
        return 2;
    }

    const char *remote_ip = argv[1];
    int remote_port = atoi(argv[2]);
    uint32_t init_ssrc = (uint32_t)strtoul(argv[3], NULL, 10);

    int remote_sock = socket(AF_INET, SOCK_DGRAM, 0);
    if (remote_sock < 0) {
        perror("socket remote");
        return 1;
    }

    struct sockaddr_in remote_addr;
    memset(&remote_addr, 0, sizeof(remote_addr));
    remote_addr.sin_family = AF_INET;
    remote_addr.sin_port = htons((uint16_t)remote_port);
    if (inet_pton(AF_INET, remote_ip, &remote_addr.sin_addr) != 1) {
        fprintf(stderr, "ERR invalid remote_ip\n");
        return 1;
    }

    char ext_ip[65];
    uint16_t ext_port = 0;
    if (perform_ip_discovery(remote_sock, &remote_addr, init_ssrc, ext_ip, sizeof(ext_ip), &ext_port) != 0) {
        fprintf(stdout, "ERR ip_discovery_failed\n");
        fflush(stdout);
        return 1;
    }

    // Bind local UDP receiver for GStreamer udpsink
    int local_sock = socket(AF_INET, SOCK_DGRAM, 0);
    if (local_sock < 0) {
        perror("socket local");
        return 1;
    }
    struct sockaddr_in local_addr;
    memset(&local_addr, 0, sizeof(local_addr));
    local_addr.sin_family = AF_INET;
    local_addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    local_addr.sin_port = 0;
    if (bind(local_sock, (struct sockaddr *)&local_addr, sizeof(local_addr)) < 0) {
        perror("bind local");
        return 1;
    }
    socklen_t slen = sizeof(local_addr);
    getsockname(local_sock, (struct sockaddr *)&local_addr, &slen);
    uint16_t local_port = ntohs(local_addr.sin_port);

    fprintf(stdout, "READY %s %u %u\n", ext_ip, (unsigned)ext_port, (unsigned)local_port);
    fflush(stdout);

    uint8_t secret_key[32];
    int has_key = 0;
    uint32_t audio_ssrc = init_ssrc;
    uint32_t video_ssrc = init_ssrc + 1;
    uint32_t nonce_counter = 1;

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    uint8_t in_buf[4096];
    uint8_t out_buf[4200];

    char line_buf[512];
    size_t line_pos = 0;

    struct pollfd pfds[2];
    pfds[0].fd = STDIN_FILENO;
    pfds[0].events = POLLIN;
    pfds[1].fd = local_sock;
    pfds[1].events = POLLIN;

    while (1) {
        int pr = poll(pfds, 2, 1000);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pr == 0) continue;

        // Handle stdin commands
        if (pfds[0].revents & (POLLIN | POLLHUP)) {
            char ch;
            ssize_t r = read(STDIN_FILENO, &ch, 1);
            if (r <= 0) break;
            if (ch == '\n' || line_pos >= sizeof(line_buf) - 1) {
                line_buf[line_pos] = '\0';
                line_pos = 0;
                if (strncmp(line_buf, "QUIT", 4) == 0) {
                    break;
                } else if (strncmp(line_buf, "KEY ", 4) == 0) {
                    char hex[128];
                    unsigned long a_s = audio_ssrc, v_s = video_ssrc;
                    if (sscanf(line_buf + 4, "%127s %lu %lu", hex, &a_s, &v_s) >= 1) {
                        if (hex_to_bytes(hex, secret_key, 32) == 0) {
                            audio_ssrc = (uint32_t)a_s;
                            video_ssrc = (uint32_t)v_s;
                            has_key = 1;
                            fprintf(stdout, "KEY_OK\n");
                            fflush(stdout);
                        }
                    }
                }
            } else if (ch != '\r') {
                line_buf[line_pos++] = ch;
            }
        }

        // Handle local RTP packets from GStreamer -> encrypt & send to Discord
        if (pfds[1].revents & POLLIN) {
            ssize_t n = recvfrom(local_sock, in_buf, sizeof(in_buf), 0, NULL, NULL);
            if (n < 12 || !has_key) continue;

            // Rewrite SSRC based on payload type (120=Opus audio, 101/103=VP8/H264 video)
            uint8_t pt = in_buf[1] & 0x7F;
            uint32_t target_ssrc = (pt == 120) ? audio_ssrc : video_ssrc;
            uint32_t ssrc_be = htonl(target_ssrc);
            memcpy(in_buf + 8, &ssrc_be, 4);

            size_t aad_len = rtp_aad_length(in_buf, (size_t)n);
            if (aad_len == 0) continue;
            size_t plain_len = (size_t)n - aad_len;

            uint8_t nonce[12];
            memset(nonce, 0, sizeof(nonce));
            uint32_t ctr_be = htonl(nonce_counter++);
            memcpy(nonce, &ctr_be, 4);

            memcpy(out_buf, in_buf, aad_len);

            int out_len = 0, fin_len = 0;
            EVP_CIPHER_CTX_reset(ctx);
            if (EVP_EncryptInit_ex(ctx, EVP_aes_256_gcm(), NULL, NULL, NULL) != 1) continue;
            if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, NULL) != 1) continue;
            if (EVP_EncryptInit_ex(ctx, NULL, NULL, secret_key, nonce) != 1) continue;
            if (EVP_EncryptUpdate(ctx, NULL, &out_len, in_buf, (int)aad_len) != 1) continue;
            if (plain_len > 0) {
                if (EVP_EncryptUpdate(ctx, out_buf + aad_len, &out_len, in_buf + aad_len, (int)plain_len) != 1) continue;
            } else {
                out_len = 0;
            }
            if (EVP_EncryptFinal_ex(ctx, out_buf + aad_len + out_len, &fin_len) != 1) continue;

            size_t cipher_len = (size_t)out_len + (size_t)fin_len;
            if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, out_buf + aad_len + cipher_len) != 1) continue;
            memcpy(out_buf + aad_len + cipher_len + 16, &ctr_be, 4);

            size_t total_len = aad_len + cipher_len + 16 + 4;
            sendto(remote_sock, out_buf, total_len, 0, (struct sockaddr *)&remote_addr, sizeof(remote_addr));
        }
    }

    EVP_CIPHER_CTX_free(ctx);
    close(local_sock);
    close(remote_sock);
    return 0;
}
