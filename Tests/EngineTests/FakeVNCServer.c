/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#include "FakeVNCServer.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

// How long one read may wait for the client.
#define READ_TIMEOUT_MS 5000
// How long the server waits for a client to connect at all.
#define ACCEPT_TIMEOUT_MS 10000

struct FakeVNC {
    int listener;
    atomic_int client;
    int port;
    int wake[2];            // written by fakevnc_free: stop waiting for a client
    atomic_bool stopping;
    pthread_t thread;
    atomic_bool finished;
    FakeVNCScenario scenario;
    void *ctx;
    FakeVNCPixelFormat format;
    SSL *tls;               // the scenario's own; NULL = the bytes go as they are
};

static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000 + (uint64_t)ts.tv_nsec / 1000000;
}

/// Waits for a client, which becomes the one served. false = none came in time.
static bool accept_client(FakeVNC *s, int timeoutMs) {
    struct pollfd p[2] = { { .fd = s->listener, .events = POLLIN }, { .fd = s->wake[0], .events = POLLIN } };
    if (poll(p, 2, timeoutMs) <= 0 || !(p[0].revents & POLLIN) || atomic_load(&s->stopping)) return false;
    int c = accept(s->listener, NULL, NULL);
    if (c < 0) return false;
    int one = 1;
    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    atomic_store(&s->client, c);
    // fakevnc_free stores `stopping` before it reads `client`, this thread the other way
    // round: one of the two sees the other's write, so a client accepted while the server is
    // being freed is either hung up on there or never served here.
    return !atomic_load(&s->stopping);
}

static void *server_main(void *arg) {
    FakeVNC *s = arg;
    if (accept_client(s, ACCEPT_TIMEOUT_MS)) s->scenario(s, s->ctx);
    atomic_store(&s->finished, true);
    return NULL;
}

bool fakevnc_next_client(FakeVNC *s, double seconds) {
    SSL_free(s->tls);
    s->tls = NULL;
    int c = atomic_exchange(&s->client, -1);
    if (c >= 0) close(c);
    return accept_client(s, (int)(seconds * 1000));
}

FakeVNC *fakevnc_start(FakeVNCScenario scenario, void *ctx) {
    FakeVNC *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    atomic_store(&s->client, -1);
    s->scenario = scenario;
    s->ctx = ctx;
    // The server's own format, until the client asks for another.
    s->format = (FakeVNCPixelFormat){ 32, 24, 0, 1, 255, 255, 255, 16, 8, 0 };

    if (pipe(s->wake) != 0) { free(s); return NULL; }
    s->listener = socket(AF_INET, SOCK_STREAM, 0);
    if (s->listener < 0) { close(s->wake[0]); close(s->wake[1]); free(s); return NULL; }
    struct sockaddr_in addr = { .sin_len = sizeof addr, .sin_family = AF_INET };
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof addr;
    if (bind(s->listener, (struct sockaddr *)&addr, sizeof addr) != 0 ||
        listen(s->listener, 1) != 0 ||
        getsockname(s->listener, (struct sockaddr *)&addr, &len) != 0 ||
        pthread_create(&s->thread, NULL, server_main, s) != 0) {
        close(s->listener);
        close(s->wake[0]);
        close(s->wake[1]);
        free(s);
        return NULL;
    }
    s->port = ntohs(addr.sin_port);
    return s;
}

int fakevnc_port(const FakeVNC *s) { return s->port; }

bool fakevnc_wait(FakeVNC *s, double seconds) {
    uint64_t deadline = now_ms() + (uint64_t)(seconds * 1000);
    while (!atomic_load(&s->finished)) {
        if (now_ms() > deadline) return false;
        usleep(5000);
    }
    return true;
}

void fakevnc_free(FakeVNC *s) {
    if (!s) return;
    atomic_store(&s->stopping, true);
    // Wakes the thread out of waiting for a client, or a scenario out of a read.
    char b = 1;
    (void)write(s->wake[1], &b, 1);
    int c = atomic_load(&s->client);
    if (c >= 0) shutdown(c, SHUT_RDWR);
    pthread_join(s->thread, NULL);
    SSL_free(s->tls);
    close(s->listener);
    if ((c = atomic_load(&s->client)) >= 0) close(c);  // the last one it had, now that the thread is gone
    close(s->wake[0]);
    close(s->wake[1]);
    free(s);
}

// MARK: - Bytes

/// poll for something to read, with what TLS has read already counted as well.
static int wait_readable(FakeVNC *s, int ms) {
    if (s->tls && SSL_pending(s->tls) > 0) return 1;
    struct pollfd p = { .fd = s->client, .events = POLLIN };
    return poll(&p, 1, ms);
}

/// recv, through TLS once it is on.
static ssize_t receive(FakeVNC *s, void *bytes, size_t n) {
    if (!s->tls) return recv(s->client, bytes, n, 0);
    int got = SSL_read(s->tls, bytes, (int)n);
    return got > 0 ? got : 0;
}

bool fakevnc_send(FakeVNC *s, const void *bytes, size_t n) {
    if (s->tls) return SSL_write(s->tls, bytes, (int)n) == (int)n;
    const uint8_t *p = bytes;
    while (n > 0) {
        ssize_t w = send(s->client, p, n, 0);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return false;
        p += w;
        n -= (size_t)w;
    }
    return true;
}

bool fakevnc_recv(FakeVNC *s, void *bytes, size_t n) {
    uint8_t *p = bytes;
    while (n > 0) {
        int r = wait_readable(s, READ_TIMEOUT_MS);
        if (r < 0 && errno == EINTR) continue;
        if (r != 1) return false;
        ssize_t got = receive(s, p, n);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return false;
        p += got;
        n -= (size_t)got;
    }
    return true;
}

long fakevnc_wait_for_close(FakeVNC *s, double seconds) {
    uint64_t deadline = now_ms() + (uint64_t)(seconds * 1000);
    long total = 0;
    uint8_t buf[4096];
    for (;;) {
        int64_t left = (int64_t)deadline - (int64_t)now_ms();
        if (left <= 0) return -1;
        int r = wait_readable(s, (int)left);
        if (r < 0 && errno == EINTR) continue;
        if (r == 0) return -1;
        ssize_t got = receive(s, buf, sizeof buf);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return total;   // closed (or reset)
        total += got;
    }
}

void fakevnc_close_client(FakeVNC *s) {
    if (s->tls) SSL_shutdown(s->tls);
    shutdown(s->client, SHUT_RDWR);
}

static bool send_u8(FakeVNC *s, uint8_t v) { return fakevnc_send(s, &v, 1); }
static bool send_u16(FakeVNC *s, uint16_t v) { v = htons(v); return fakevnc_send(s, &v, 2); }
static bool send_u32(FakeVNC *s, uint32_t v) { v = htonl(v); return fakevnc_send(s, &v, 4); }
static bool recv_u8(FakeVNC *s, uint8_t *v) { return fakevnc_recv(s, v, 1); }
static bool recv_u16(FakeVNC *s, uint16_t *v) {
    if (!fakevnc_recv(s, v, 2)) return false;
    *v = ntohs(*v);
    return true;
}
static bool recv_u32(FakeVNC *s, uint32_t *v) {
    if (!fakevnc_recv(s, v, 4)) return false;
    *v = ntohl(*v);
    return true;
}

// MARK: - TLS

static bool make_certificate(X509 **certificate, EVP_PKEY **certificateKey) {
    EVP_PKEY *key = EVP_EC_gen("P-256");
    X509 *x = X509_new();
    X509_NAME *name = X509_NAME_new();
    X509_EXTENSION *address = X509V3_EXT_conf_nid(NULL, NULL, NID_subject_alt_name, "IP:127.0.0.1");
    bool made = key && x && name && address && X509_set_version(x, 2) &&
        ASN1_INTEGER_set(X509_get_serialNumber(x), 1) &&
        X509_gmtime_adj(X509_getm_notBefore(x), -3600) &&
        X509_gmtime_adj(X509_getm_notAfter(x), 24 * 3600) && X509_set_pubkey(x, key) &&
        X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char *)"Test server", -1, -1, 0) &&
        X509_set_subject_name(x, name) && X509_set_issuer_name(x, name) && X509_add_ext(x, address, -1) &&
        X509_sign(x, key, EVP_sha256()) > 0;
    X509_EXTENSION_free(address);
    X509_NAME_free(name);
    if (!made) {
        X509_free(x);
        EVP_PKEY_free(key);
        return false;
    }
    *certificate = x;
    *certificateKey = key;
    return true;
}

static pthread_once_t ownOnce = PTHREAD_ONCE_INIT;
static X509 *ownCertificate;
static EVP_PKEY *ownKey;

static void make_own_certificate(void) { make_certificate(&ownCertificate, &ownKey); }

bool fakevnc_write_certificate(const char *path, bool theirs) {
    X509 *other = NULL;
    EVP_PKEY *otherKey = NULL;
    if (theirs) pthread_once(&ownOnce, make_own_certificate);
    else make_certificate(&other, &otherKey);
    X509 *certificate = theirs ? ownCertificate : other;
    FILE *f = certificate ? fopen(path, "w") : NULL;
    bool written = f && PEM_write_X509(f, certificate) == 1;
    if (f && fclose(f) != 0) written = false;
    X509_free(other);
    EVP_PKEY_free(otherKey);
    return written;
}

bool fakevnc_start_tls(FakeVNC *s, bool withCertificate) {
    SSL_CTX *ctx = SSL_CTX_new(TLS_server_method());
    if (!ctx) return false;
    bool ready;
    if (withCertificate) {
        pthread_once(&ownOnce, make_own_certificate);
        ready = ownCertificate && SSL_CTX_use_certificate(ctx, ownCertificate) == 1 &&
                SSL_CTX_use_PrivateKey(ctx, ownKey) == 1;
    } else {
        // Nobody proves who they are: only TLS up to 1.2 can do that.
        ready = SSL_CTX_set_max_proto_version(ctx, TLS1_2_VERSION) == 1 &&
                SSL_CTX_set_cipher_list(ctx, "aNULL:@SECLEVEL=0") == 1 && SSL_CTX_set_dh_auto(ctx, 1) == 1;
    }
    // A client that goes quiet in the middle of the handshake, or of a record.
    struct timeval limit = { .tv_sec = READ_TIMEOUT_MS / 1000 };
    setsockopt(s->client, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
    SSL *tls = ready ? SSL_new(ctx) : NULL;
    SSL_CTX_free(ctx);
    if (!tls || SSL_set_fd(tls, s->client) != 1 || SSL_accept(tls) != 1) {
        SSL_free(tls);
        return false;
    }
    s->tls = tls;
    return true;
}

// MARK: - Handshake

bool fakevnc_version(FakeVNC *s, const char *serverVersion, char clientVersion[13]) {
    if (!fakevnc_send(s, serverVersion, strlen(serverVersion))) return false;
    if (!fakevnc_recv(s, clientVersion, 12)) return false;
    clientVersion[12] = 0;
    return true;
}

bool fakevnc_offer(FakeVNC *s, const uint8_t *types, int count, uint8_t *chosen) {
    if (!send_u8(s, (uint8_t)count) || !fakevnc_send(s, types, (size_t)count)) return false;
    return recv_u8(s, chosen);
}

bool fakevnc_refuse(FakeVNC *s, const char *reason) {
    return send_u8(s, 0) && send_u32(s, (uint32_t)strlen(reason)) &&
           fakevnc_send(s, reason, strlen(reason));
}

bool fakevnc_vencrypt(FakeVNC *s, const uint32_t *kinds, int count, uint32_t *chosen) {
    const uint8_t version[2] = { 0, 2 };
    uint8_t theirs[2];
    if (!fakevnc_send(s, version, 2) || !fakevnc_recv(s, theirs, 2) || !send_u8(s, 0)) return false;
    if (!send_u8(s, (uint8_t)count)) return false;
    for (int i = 0; i < count; i++)
        if (!send_u32(s, kinds[i])) return false;
    if (!recv_u32(s, chosen)) return false;
    if (*chosen < 257) return true;   // Plain, and the logons of RFB itself, without TLS
    return send_u8(s, 1) && fakevnc_start_tls(s, *chosen >= 260);
}

bool fakevnc_security_result(FakeVNC *s, bool ok, const char *reason) {
    if (!send_u32(s, ok ? 0 : 1)) return false;
    if (ok || !reason) return true;
    return send_u32(s, (uint32_t)strlen(reason)) && fakevnc_send(s, reason, strlen(reason));
}

static bool send_format(FakeVNC *s, const FakeVNCPixelFormat *f) {
    uint8_t pad[3] = { 0 };
    return send_u8(s, f->bitsPerPixel) && send_u8(s, f->depth) && send_u8(s, f->bigEndian) &&
           send_u8(s, f->trueColour) && send_u16(s, f->redMax) && send_u16(s, f->greenMax) &&
           send_u16(s, f->blueMax) && send_u8(s, f->redShift) && send_u8(s, f->greenShift) &&
           send_u8(s, f->blueShift) && fakevnc_send(s, pad, 3);
}

static bool recv_format(FakeVNC *s, FakeVNCPixelFormat *f) {
    uint8_t pad[3];
    return recv_u8(s, &f->bitsPerPixel) && recv_u8(s, &f->depth) && recv_u8(s, &f->bigEndian) &&
           recv_u8(s, &f->trueColour) && recv_u16(s, &f->redMax) && recv_u16(s, &f->greenMax) &&
           recv_u16(s, &f->blueMax) && recv_u8(s, &f->redShift) && recv_u8(s, &f->greenShift) &&
           recv_u8(s, &f->blueShift) && fakevnc_recv(s, pad, 3);
}

bool fakevnc_init(FakeVNC *s, int width, int height, const char *name, uint8_t *shared) {
    uint8_t flag = 0;
    if (!recv_u8(s, &flag)) return false;
    if (shared) *shared = flag;
    FakeVNCPixelFormat own = { 32, 24, 0, 1, 255, 255, 255, 16, 8, 0 };
    return send_u16(s, (uint16_t)width) && send_u16(s, (uint16_t)height) && send_format(s, &own) &&
           send_u32(s, (uint32_t)strlen(name)) && fakevnc_send(s, name, strlen(name));
}

// MARK: - Client messages

bool fakevnc_next(FakeVNC *s, FakeVNCMessage *m) {
    memset(m, 0, sizeof *m);
    uint8_t type;
    if (!recv_u8(s, &type)) return false;
    m->type = type;
    uint8_t pad[3];
    switch (type) {
    case FAKEVNC_SET_PIXEL_FORMAT:
        if (!fakevnc_recv(s, pad, 3) || !recv_format(s, &m->format)) return false;
        s->format = m->format;
        return true;
    case FAKEVNC_SET_ENCODINGS: {
        uint16_t count;
        if (!fakevnc_recv(s, pad, 1) || !recv_u16(s, &count)) return false;
        for (uint16_t i = 0; i < count; i++) {
            uint32_t e;
            if (!recv_u32(s, &e)) return false;
            if (m->encodingCount < 64) m->encodings[m->encodingCount++] = (int32_t)e;
        }
        return true;
    }
    case FAKEVNC_UPDATE_REQUEST: {
        uint8_t inc;
        if (!recv_u8(s, &inc)) return false;
        m->incremental = inc != 0;
        return recv_u16(s, &m->x) && recv_u16(s, &m->y) && recv_u16(s, &m->w) && recv_u16(s, &m->h);
    }
    case FAKEVNC_KEY: {
        uint8_t down;
        if (!recv_u8(s, &down) || !fakevnc_recv(s, pad, 2) || !recv_u32(s, &m->key)) return false;
        m->down = down != 0;
        return true;
    }
    case FAKEVNC_POINTER:
        return recv_u8(s, &m->mask) && recv_u16(s, &m->px) && recv_u16(s, &m->py);
    case FAKEVNC_CUT_TEXT: {
        uint32_t len;
        if (!fakevnc_recv(s, pad, 3) || !recv_u32(s, &len)) return false;
        // Negative lengths are the extended clipboard, which this server never offers.
        if (len > 1u << 20) return false;
        m->textLength = len;
        char *buf = malloc(len ? len : 1);
        if (!buf) return false;
        bool ok = fakevnc_recv(s, buf, len);
        if (ok) {
            size_t keep = len < sizeof m->text - 1 ? len : sizeof m->text - 1;
            memcpy(m->text, buf, keep);
            m->text[keep] = 0;
        }
        free(buf);
        return ok;
    }
    default:
        // Anything else would mean the client sent a message this server never invited.
        return false;
    }
}

bool fakevnc_next_of_type(FakeVNC *s, int type, FakeVNCMessage *m) {
    for (;;) {
        if (!fakevnc_next(s, m)) return false;
        if (m->type == type) return true;
    }
}

FakeVNCPixelFormat fakevnc_client_format(const FakeVNC *s) { return s->format; }

// MARK: - Server messages

static size_t put_pixel(const FakeVNCPixelFormat *f, uint32_t rgb, uint8_t *out) {
    uint32_t r = (rgb >> 16) & 0xFF, g = (rgb >> 8) & 0xFF, b = rgb & 0xFF;
    uint32_t v = ((r * f->redMax + 127) / 255) << f->redShift |
                 ((g * f->greenMax + 127) / 255) << f->greenShift |
                 ((b * f->blueMax + 127) / 255) << f->blueShift;
    size_t n = f->bitsPerPixel / 8;
    for (size_t i = 0; i < n; i++) {
        size_t shift = f->bigEndian ? (n - 1 - i) * 8 : i * 8;
        out[i] = (uint8_t)(v >> shift);
    }
    return n;
}

static bool send_rect_header(FakeVNC *s, int x, int y, int w, int h, int32_t encoding) {
    return send_u16(s, (uint16_t)x) && send_u16(s, (uint16_t)y) && send_u16(s, (uint16_t)w) &&
           send_u16(s, (uint16_t)h) && send_u32(s, (uint32_t)encoding);
}

static bool send_pixels(FakeVNC *s, int count, const uint32_t *rgb) {
    size_t bpp = s->format.bitsPerPixel / 8;
    uint8_t *buf = malloc((size_t)count * bpp);
    if (!buf) return false;
    uint8_t *p = buf;
    for (int i = 0; i < count; i++) p += put_pixel(&s->format, rgb[i], p);
    bool ok = fakevnc_send(s, buf, (size_t)count * bpp);
    free(buf);
    return ok;
}

bool fakevnc_send_raw(FakeVNC *s, int x, int y, int w, int h, const uint32_t *rgb) {
    uint8_t head[4] = { 0, 0, 0, 1 };   // FramebufferUpdate, padding, one rectangle
    return fakevnc_send(s, head, 4) && send_rect_header(s, x, y, w, h, 0) &&
           send_pixels(s, w * h, rgb);
}

bool fakevnc_send_cursor(FakeVNC *s, int hotX, int hotY, int w, int h,
                         const uint32_t *rgb, const uint8_t *mask) {
    uint8_t head[4] = { 0, 0, 0, 1 };
    // RichCursor pseudo-encoding: the rectangle's position is the hot spot.
    return fakevnc_send(s, head, 4) && send_rect_header(s, hotX, hotY, w, h, -239) &&
           send_pixels(s, w * h, rgb) && fakevnc_send(s, mask, (size_t)((w + 7) / 8) * (size_t)h);
}

bool fakevnc_send_cut_text(FakeVNC *s, const char *bytes, size_t n) {
    uint8_t head[4] = { 3, 0, 0, 0 };
    return fakevnc_send(s, head, 4) && send_u32(s, (uint32_t)n) && fakevnc_send(s, bytes, n);
}
