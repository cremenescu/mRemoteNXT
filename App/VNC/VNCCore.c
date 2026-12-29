/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#include "VNCCore.h"
#include "../LogPrivacy.h"

#include <rfb/rfbclient.h>
#include <openssl/ssl.h>

#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

// MARK: - LibVNCClient's messages
//
// LibVNCClient reports what went wrong only through its log functions, which are global.
// Every connection runs on its own thread, so the last lines are kept per thread: when a
// step fails, they are that connection's own explanation.

static __thread char t_lastLog[512];
static __thread char t_lastErr[512];

static pthread_mutex_t g_logLock = PTHREAD_MUTEX_INITIALIZER;
static FILE *g_logFile = NULL;

// Keeps a message for the tab, as much of it as `dest` takes, and writes it into the log without
// the names in it (LogPrivacy.c). For that the message has to be whole: cut short, it would no
// longer be the one that format makes.
static void write_line(char *dest, size_t size, const char *format, va_list ap) {
    char *line = NULL;
    if (vasprintf(&line, format, ap) < 0) return;
    size_t n = strlen(line);
    while (n && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = 0;
    if (!n) {
        free(line);
        return;
    }
    snprintf(dest, size, "%s", line);
    pthread_mutex_lock(&g_logLock);
    if (g_logFile) {
        time_t now = time(NULL);
        struct tm tm;
        localtime_r(&now, &tm);
        char stamp[32];
        strftime(stamp, sizeof stamp, "%Y-%m-%d %H:%M:%S", &tm);
        fprintf(g_logFile, "%s [%p] ", stamp, (void *)pthread_self());
        logprivacy_write(LOGPRIVACY_VNC, g_logFile, line, format);
        fputc('\n', g_logFile);
        fflush(g_logFile);
    }
    pthread_mutex_unlock(&g_logLock);
    free(line);
}

static void vnc_log(const char *format, ...) {
    va_list ap;
    va_start(ap, format);
    write_line(t_lastLog, sizeof t_lastLog, format, ap);
    va_end(ap);
}

static void vnc_err(const char *format, ...) {
    va_list ap;
    va_start(ap, format);
    write_line(t_lastErr, sizeof t_lastErr, format, ap);
    va_end(ap);
}

static void clear_messages(void) {
    t_lastLog[0] = 0;
    t_lastErr[0] = 0;
}

/// The most telling of what was logged since clear_messages: an error when there is one.
static const char *last_message(void) {
    return t_lastErr[0] ? t_lastErr : t_lastLog;
}

void vnccore_set_diagnostic_logging(bool enabled, const char *dir) {
    pthread_mutex_lock(&g_logLock);
    if (g_logFile) {
        fclose(g_logFile);
        g_logFile = NULL;
    }
    if (enabled && dir && *dir) {
        char path[1024];
        snprintf(path, sizeof path, "%s/mRemoteNXT-VNC.log", dir);
        g_logFile = fopen(path, "a");
    }
    pthread_mutex_unlock(&g_logLock);
}

// MARK: - State

enum { EV_POINTER = 1, EV_KEY = 2, EV_CLIPBOARD = 3 };

/// Where the question of onLogon stands.
typedef enum { LOGON_NOT_ASKED, LOGON_ASKED, LOGON_ALLOWED, LOGON_REFUSED } LogonAnswer;

typedef struct {
    int type;
    int a, b, c;   // pointer: x, y, mask — key: keysym, down
    char *text;    // clipboard: the text, freed once it is sent or dropped
} VNCEvent;

#define QUEUE_SIZE 1024

struct VNCCore {
    // Configuration, owned copies.
    char *host;
    int port;
    char *username;
    char *password;
    char *encodings;
    bool eightBit;
    int auth;
    char *anchors;
    VNCCoreCallbacks cb;
    void *ctx;

    // Shared with the caller's thread, under lock.
    pthread_mutex_t lock;
    bool started;
    bool stopping;
    bool connected;
    int sock;           // the connection's socket while it is open, -1 otherwise
    int wake[2];        // self-pipe: input is waiting, or the connection is asked to end
    VNCEvent events[QUEUE_SIZE];
    int head, count;
    LogonAnswer logon;
    pthread_cond_t answered;  // `logon` has its answer, or the connection is asked to end

    // The connection thread's own.
    rfbClient *client;
    bool serverIsMac;
    bool missingPassword;
    bool refusedPlain;
    bool notTrusted;    // the server was not to have the password
    bool serverLeft;    // it hung up while the question was waiting for its answer
    uint32_t lut[256];  // 8-bit colour: BGR233 -> the display's 32-bit pixel
    uint32_t *display;  // 8-bit colour: the desktop converted for display
    int width, height;
    bool dirty;
    uint64_t lastImageAt;
};

static int g_clientTag;  // the address tags the core in LibVNCClient's per-client data

static VNCCore *core_of(rfbClient *cl) {
    return (VNCCore *)rfbClientGetClientData(cl, &g_clientTag);
}

static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000 + (uint64_t)ts.tv_nsec / 1000000;
}

static bool is_stopping(VNCCore *c) {
    pthread_mutex_lock(&c->lock);
    bool s = c->stopping;
    pthread_mutex_unlock(&c->lock);
    return s;
}

static void wake_thread(VNCCore *c) {
    char b = 1;
    // The pipe is non-blocking: when it is full, the thread has a wake-up waiting anyway.
    (void)write(c->wake[1], &b, 1);
}

static char *dup_or_empty(const char *s) {
    return strdup(s ? s : "");
}

// MARK: - Text

/// UTF-8 to ISO 8859-1, which is all the classic clipboard message carries. What Latin-1
/// cannot hold becomes '?'.
static char *utf8_to_latin1(const char *in, int *outLen) {
    size_t n = strlen(in);
    char *out = malloc(n + 1);
    if (!out) return NULL;
    size_t o = 0;
    const unsigned char *p = (const unsigned char *)in;
    while (*p) {
        uint32_t cp;
        int extra;
        if (*p < 0x80) { cp = *p; extra = 0; }
        else if ((*p & 0xE0) == 0xC0) { cp = *p & 0x1F; extra = 1; }
        else if ((*p & 0xF0) == 0xE0) { cp = *p & 0x0F; extra = 2; }
        else if ((*p & 0xF8) == 0xF0) { cp = *p & 0x07; extra = 3; }
        else { p++; out[o++] = '?'; continue; }
        p++;
        bool ok = true;
        for (int i = 0; i < extra; i++) {
            if ((*p & 0xC0) != 0x80) { ok = false; break; }
            cp = (cp << 6) | (*p & 0x3F);
            p++;
        }
        out[o++] = (ok && cp <= 0xFF) ? (char)cp : '?';
    }
    out[o] = 0;
    *outLen = (int)o;
    return out;
}

static char *latin1_to_utf8(const char *in, int len) {
    char *out = malloc((size_t)len * 2 + 1);
    if (!out) return NULL;
    size_t o = 0;
    for (int i = 0; i < len; i++) {
        unsigned char ch = (unsigned char)in[i];
        if (!ch) break;
        if (ch < 0x80) out[o++] = (char)ch;
        else { out[o++] = (char)(0xC0 | (ch >> 6)); out[o++] = (char)(0x80 | (ch & 0x3F)); }
    }
    out[o] = 0;
    return out;
}

// MARK: - LibVNCClient callbacks (connection thread)

/// Whether the server hung up. Once it is the client's turn to log on it only waits, so there
/// is nothing to read from it but the end, or the alert TLS says goodbye with: a record of its
/// own kind up to TLS 1.2, the newest that goes without a certificate.
static bool server_left(rfbClient *cl) {
    uint8_t first;
    ssize_t n = recv(cl->sock, &first, 1, MSG_PEEK | MSG_DONTWAIT);
    if (n < 0) return errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR;
    return n == 0 || (cl->tlsSession && first == SSL3_RT_ALERT);
}

/// Whether the server may have what this logon is about to send it. Asks, and waits for the
/// answer for as long as it takes. LibVNCClient is told of a "no" as of a missing password: it
/// sends nothing and gives up.
static bool may_log_on(VNCCore *c, rfbClient *cl, bool passwordSent) {
    // The kinds of TLS without a certificate are encrypted too, for whoever answered. With one,
    // LibVNCClient has checked it by now: a certificate that does not hold ends the handshake.
    bool verified = cl->authScheme == rfbVeNCrypt &&
                    (cl->subAuthScheme == rfbVeNCryptX509VNC || cl->subAuthScheme == rfbVeNCryptX509Plain);
    bool allowed = verified || !passwordSent;
    if (c->cb.onLogon) {
        pthread_mutex_lock(&c->lock);
        c->logon = LOGON_ASKED;
        pthread_mutex_unlock(&c->lock);
        c->cb.onLogon(c->ctx, verified, passwordSent);
        pthread_mutex_lock(&c->lock);
        while (c->logon == LOGON_ASKED && !c->stopping) pthread_cond_wait(&c->answered, &c->lock);
        bool closing = c->stopping;
        allowed = c->logon == LOGON_ALLOWED;
        pthread_mutex_unlock(&c->lock);
        if (closing) return false;
    }
    if (!allowed) {
        c->notTrusted = true;
        vnc_log("The password was not sent: the server has not proved who it is");
        return false;
    }
    if (server_left(cl)) {
        c->serverLeft = true;
        vnc_log("The server hung up before it was answered");
        return false;
    }
    return true;
}

static char *cb_get_password(rfbClient *cl) {
    VNCCore *c = core_of(cl);
    if (!c->password[0]) {
        c->missingPassword = true;
        return NULL;
    }
    return may_log_on(c, cl, false) ? strdup(c->password) : NULL;
}

static rfbCredential *cb_get_credential(rfbClient *cl, int type) {
    VNCCore *c = core_of(cl);
    if (type == rfbCredentialTypeX509) {
        if (!c->anchors) return NULL;
        rfbCredential *cred = calloc(1, sizeof *cred);
        if (!cred) return NULL;
        cred->x509Credential.x509CACertFile = strdup(c->anchors);
        cred->x509Credential.x509CrlVerifyMode = rfbX509CrlVerifyNone;
        return cred;
    }
    if (type != rfbCredentialTypeUser) return NULL;
    // VeNCrypt "Plain" without TLS would send the account's password as it is.
    if (cl->authScheme == rfbVeNCrypt && cl->subAuthScheme == rfbVeNCryptPlain) {
        c->refusedPlain = true;
        return NULL;
    }
    if (!c->password[0]) {
        c->missingPassword = true;
        return NULL;
    }
    if (!may_log_on(c, cl, true)) return NULL;
    rfbCredential *cred = calloc(1, sizeof *cred);
    if (!cred) return NULL;
    cred->userCredential.username = strdup(c->username);
    cred->userCredential.password = strdup(c->password);
    return cred;
}

static rfbBool cb_malloc_framebuffer(rfbClient *cl) {
    VNCCore *c = core_of(cl);
    int w = cl->width, h = cl->height;
    if (w <= 0 || h <= 0 || w > 16384 || h > 16384) {
        vnc_err("Desktop size %dx%d is out of range", w, h);
        return FALSE;
    }
    size_t bytes = (size_t)cl->format.bitsPerPixel / 8;
    free(cl->frameBuffer);
    cl->frameBuffer = calloc((size_t)w * (size_t)h, bytes);
    if (!cl->frameBuffer) return FALSE;
    if (c->eightBit) {
        free(c->display);
        c->display = calloc((size_t)w * (size_t)h, sizeof(uint32_t));
        if (!c->display) return FALSE;
    }
    c->width = w;
    c->height = h;
    c->dirty = true;
    return TRUE;
}

static void cb_got_update(rfbClient *cl, int x, int y, int w, int h) {
    VNCCore *c = core_of(cl);
    c->dirty = true;
    if (!c->eightBit || !c->display) return;
    // 8-bit colour: the rectangle just decoded is converted for display as it arrives.
    int x0 = x < 0 ? 0 : x, y0 = y < 0 ? 0 : y;
    int x1 = x + w > c->width ? c->width : x + w;
    int y1 = y + h > c->height ? c->height : y + h;
    const uint8_t *fb = cl->frameBuffer;
    for (int row = y0; row < y1; row++) {
        const uint8_t *src = fb + (size_t)row * (size_t)c->width;
        uint32_t *dst = c->display + (size_t)row * (size_t)c->width;
        for (int col = x0; col < x1; col++) dst[col] = c->lut[src[col]];
    }
}

static void cb_cursor_shape(rfbClient *cl, int xhot, int yhot, int width, int height, int bytesPerPixel) {
    VNCCore *c = core_of(cl);
    if (!c->cb.onCursorShape || !cl->rcSource || !cl->rcMask) return;
    if (width <= 0 || height <= 0 || width > 512 || height > 512) return;
    size_t n = (size_t)width * (size_t)height;
    uint32_t *out = malloc(n * 4);
    if (!out) return;
    for (size_t i = 0; i < n; i++) {
        uint32_t px = 0;
        if (bytesPerPixel == 4) px = ((const uint32_t *)cl->rcSource)[i] & 0x00FFFFFFu;
        else if (bytesPerPixel == 1) px = c->lut[cl->rcSource[i]];
        // Opaque or fully transparent, so the colour is already premultiplied.
        out[i] = cl->rcMask[i] ? (px | 0xFF000000u) : 0;
    }
    c->cb.onCursorShape(c->ctx, (const uint8_t *)out, width, height, xhot, yhot);
    free(out);
}

static void cb_cut_text(rfbClient *cl, const char *text, int len) {
    VNCCore *c = core_of(cl);
    if (!c->cb.onClipboardText || !text || len <= 0) return;
    char *utf8 = latin1_to_utf8(text, len);
    if (!utf8) return;
    c->cb.onClipboardText(c->ctx, utf8);
    free(utf8);
}

static void cb_cut_text_utf8(rfbClient *cl, const char *text, int len) {
    VNCCore *c = core_of(cl);
    if (!c->cb.onClipboardText || !text || len <= 0) return;
    char *copy = malloc((size_t)len + 1);
    if (!copy) return;
    memcpy(copy, text, (size_t)len);
    copy[len] = 0;
    c->cb.onClipboardText(c->ctx, copy);
    free(copy);
}

static void cb_keyboard_leds(rfbClient *cl, int value, int pad) {
    (void)cl; (void)value; (void)pad;
}

// MARK: - Connection thread

static void tune_socket(int s) {
    int one = 1;
    // A write to a connection the server has closed must fail, not kill the app.
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    // A server that vanishes without closing is noticed within a minute or so.
    setsockopt(s, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof one);
    int idle = 30, interval = 10, count = 3;
    setsockopt(s, IPPROTO_TCP, TCP_KEEPALIVE, &idle, sizeof idle);
    setsockopt(s, IPPROTO_TCP, TCP_KEEPINTVL, &interval, sizeof interval);
    setsockopt(s, IPPROTO_TCP, TCP_KEEPCNT, &count, sizeof count);
}

/// Whether the server is Apple's: Screen Sharing and Remote Management announce protocol
/// version 3.889, which no other server uses. Read without taking it off the socket, so the
/// handshake that follows sees the same bytes.
static bool peek_is_apple(VNCCore *c, int sock) {
    static const char apple[12] = { 'R', 'F', 'B', ' ', '0', '0', '3', '.', '8', '8', '9', '\n' };
    char buf[12];
    uint64_t deadline = now_ms() + 15000;
    while (now_ms() < deadline && !is_stopping(c)) {
        ssize_t n = recv(sock, buf, sizeof buf, MSG_PEEK);
        if (n == (ssize_t)sizeof buf) return memcmp(buf, apple, sizeof buf) == 0;
        if (n == 0) return false;
        if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) return false;
        if (n > 0) {
            usleep(20000);
            continue;
        }
        fd_set fds;
        FD_ZERO(&fds);
        FD_SET(sock, &fds);
        struct timeval tv = { 0, 100000 };
        select(sock + 1, &fds, NULL, NULL, &tv);
    }
    return false;
}

/// Why the handshake failed, as a localization key.
static const char *handshake_reason(VNCCore *c, rfbClient *cl) {
    if (c->refusedPlain) return "VNC.Reason.PlainRefused";
    if (c->notTrusted) return "VNC.Reason.NotTrusted";
    if (c->serverLeft) return "VNC.Reason.ConnectionLost";
    if (strstr(t_lastLog, "Not a valid VNC server")) return "VNC.Reason.NotVNC";
    if (cl->authScheme == 0) {
        if (strstr(t_lastLog, "Unknown authentication scheme")) {
            if (c->serverIsMac && c->auth == VNCCORE_AUTH_VNC && !c->username[0])
                return "VNC.Reason.MacNeedsUser";
            return "VNC.Reason.NoCommonLogon";
        }
        if (strstr(t_lastLog, "VNC connection failed")) return "VNC.Reason.ServerRefused";
        return "VNC.Reason.HandshakeFailed";
    }
    if ((cl->authScheme == rfbTLS || cl->authScheme == rfbVeNCrypt) && !cl->tlsSession)
        return "VNC.Reason.TLSFailed";
    if (c->missingPassword) return "VNC.Reason.NoPassword";
    return "VNC.Reason.LogonFailed";
}

/// 1 = the server has something to read, 0 = timed out or woken for input, -1 = broken.
static int wait_for_server(VNCCore *c, int timeoutMs) {
    rfbClient *cl = c->client;
    // Already read off the socket: select would not see it.
    if (cl->buffered > 0) return 1;
    if (cl->tlsSession && SSL_pending((SSL *)cl->tlsSession) > 0) return 1;
    fd_set fds;
    FD_ZERO(&fds);
    FD_SET(cl->sock, &fds);
    FD_SET(c->wake[0], &fds);
    int maxfd = cl->sock > c->wake[0] ? cl->sock : c->wake[0];
    if (timeoutMs < 0) timeoutMs = 0;
    struct timeval tv = { timeoutMs / 1000, (timeoutMs % 1000) * 1000 };
    int n = select(maxfd + 1, &fds, NULL, NULL, &tv);
    if (n < 0) return errno == EINTR ? 0 : -1;
    if (FD_ISSET(c->wake[0], &fds)) {
        char drain[64];
        while (read(c->wake[0], drain, sizeof drain) > 0) {}
    }
    return FD_ISSET(cl->sock, &fds) ? 1 : 0;
}

static bool send_clipboard(rfbClient *cl, const char *utf8) {
    int len = (int)strlen(utf8);
    if (cl->extendedClipboardServerCapabilities && SendClientCutTextUTF8(cl, (char *)utf8, len))
        return true;
    int latinLen = 0;
    char *latin1 = utf8_to_latin1(utf8, &latinLen);
    if (!latin1) return true;
    rfbBool ok = SendClientCutText(cl, latin1, latinLen);
    free(latin1);
    return ok;
}

/// Sends what the caller queued, in order. false = the connection broke.
static bool send_input(VNCCore *c) {
    static __thread VNCEvent batch[QUEUE_SIZE];
    pthread_mutex_lock(&c->lock);
    int n = c->count;
    for (int i = 0; i < n; i++) batch[i] = c->events[(c->head + i) % QUEUE_SIZE];
    c->head = 0;
    c->count = 0;
    pthread_mutex_unlock(&c->lock);

    rfbClient *cl = c->client;
    bool ok = true;
    for (int i = 0; i < n; i++) {
        if (ok && batch[i].type == EV_POINTER)
            ok = SendPointerEvent(cl, batch[i].a, batch[i].b, batch[i].c);
        else if (ok && batch[i].type == EV_KEY)
            ok = SendKeyEvent(cl, (uint32_t)batch[i].a, batch[i].b ? TRUE : FALSE);
        else if (ok && batch[i].type == EV_CLIPBOARD)
            ok = send_clipboard(cl, batch[i].text);
        free(batch[i].text);
    }
    return ok;
}

static void deliver_image(VNCCore *c) {
    c->dirty = false;
    c->lastImageAt = now_ms();
    if (!c->cb.onImage || c->width <= 0 || c->height <= 0) return;
    const uint8_t *pixels = c->eightBit ? (const uint8_t *)c->display : c->client->frameBuffer;
    if (!pixels) return;
    c->cb.onImage(c->ctx, pixels, c->width, c->height, c->width * 4);
}

/// Closes the connection and gives back what it held.
static void close_connection(VNCCore *c) {
    pthread_mutex_lock(&c->lock);
    c->sock = -1;
    c->connected = false;
    pthread_mutex_unlock(&c->lock);
    rfbClient *cl = c->client;
    c->client = NULL;
    if (cl) {
        uint8_t *framebuffer = cl->frameBuffer;
        rfbClientCleanup(cl);  // closes the socket; the framebuffer is ours to free
        free(framebuffer);
    }
    free(c->display);
    c->display = NULL;
}

static void *connection_main(void *arg) {
    VNCCore *c = arg;
    const char *reason = NULL;
    char error[512] = "";
    bool again = false;

connect:
    clear_messages();

    rfbClient *cl = c->eightBit ? rfbGetClient(8, 1, 1) : rfbGetClient(8, 3, 4);
    if (!cl) {
        reason = "VNC.Reason.HandshakeFailed";
        goto done;
    }
    c->client = cl;
    rfbClientSetClientData(cl, &g_clientTag, c);
    if (!c->eightBit) {
        // B G R X in memory: what the display takes without converting.
        cl->format.redShift = 16;
        cl->format.greenShift = 8;
        cl->format.blueShift = 0;
    } else {
        // JPEG needs true colour.
        cl->appData.enableJPEG = FALSE;
    }
    cl->appData.encodingsString = c->encodings;
    cl->appData.useRemoteCursor = TRUE;
    cl->appData.shareDesktop = TRUE;
    cl->connectTimeout = 20;
    // Only while connecting: a server that accepts the connection and then says nothing is
    // given up on. Afterwards a quiet desktop is normal, and keepalive notices a dead one.
    cl->readTimeout = 60;
    cl->GetPassword = cb_get_password;
    cl->GetCredential = cb_get_credential;
    cl->MallocFrameBuffer = cb_malloc_framebuffer;
    cl->GotFrameBufferUpdate = cb_got_update;
    cl->GotCursorShape = cb_cursor_shape;
    cl->GotXCutText = cb_cut_text;
    cl->GotXCutTextUTF8 = cb_cut_text_utf8;
    cl->HandleKeyboardLedState = cb_keyboard_leds;
    free(cl->serverHost);
    cl->serverHost = strdup(c->host);
    cl->serverPort = c->port;

    if (c->auth == VNCCORE_AUTH_WINDOWS) {
        static const uint32_t windows[] = { rfbUltraMSLogonII, rfbNoAuth, 0 };
        SetClientAuthSchemes(cl, windows, -1);
    } else if (c->username[0]) {
        static const uint32_t withUser[] = { rfbNoAuth, rfbVncAuth, rfbTLS, rfbVeNCrypt, rfbARD, 0 };
        SetClientAuthSchemes(cl, withUser, -1);
    } else {
        // Apple's logon needs an account name; without one the VNC password is the way in.
        static const uint32_t passwordOnly[] = { rfbNoAuth, rfbVncAuth, rfbTLS, rfbVeNCrypt, 0 };
        SetClientAuthSchemes(cl, passwordOnly, -1);
    }

    for (int i = 0; i < 256; i++) {
        uint32_t r = (uint32_t)(i & 7) * 255 / 7;
        uint32_t g = (uint32_t)((i >> 3) & 7) * 255 / 7;
        uint32_t b = (uint32_t)((i >> 6) & 3) * 255 / 3;
        c->lut[i] = (r << 16) | (g << 8) | b;
    }

    if (is_stopping(c)) goto done;

    // 1. The connection.
    clear_messages();
    if (!ConnectToRFBServer(cl, c->host, c->port)) {
        snprintf(error, sizeof error, "%s", last_message());
        reason = strstr(t_lastErr, "getaddrinfo") ? "VNC.Reason.HostNotFound" : "VNC.Reason.Unreachable";
        goto done;
    }
    pthread_mutex_lock(&c->lock);
    bool stopNow = c->stopping;
    if (!stopNow) c->sock = cl->sock;
    pthread_mutex_unlock(&c->lock);
    if (stopNow) goto done;
    tune_socket(cl->sock);

    // 2. Handshake and logon.
    c->serverIsMac = peek_is_apple(c, cl->sock);
    clear_messages();
    if (!InitialiseRFBConnection(cl)) {
        // A server waits only so long for a logon (UltraVNC up to 1.6 for 30 seconds), and the
        // user may take longer to answer. After a yes the connection is made again, once.
        if (c->serverLeft && !again && !is_stopping(c)) {
            vnc_log("Connecting again");
            c->serverLeft = false;
            again = true;
            close_connection(c);
            goto connect;
        }
        reason = handshake_reason(c, cl);
        // LibVNCClient clears OpenSSL's errors before it returns. After a failed TLS handshake
        // the one line of its log worth showing is the certificate check's verdict; any other
        // is a step it was at ("Selecting security type 258"), and the reason stands alone.
        const char *detail = last_message();
        if (strcmp(reason, "VNC.Reason.TLSFailed") == 0 &&
            strncmp(detail, "Could not verify server certificate", 35) != 0)
            detail = "";
        // Its line about these two ("Reading credential failed") is about the answer it did not get.
        if (c->notTrusted || c->serverLeft) detail = "";
        snprintf(error, sizeof error, "%s", detail);
        goto done;
    }
    if (cl->authScheme == rfbARD) c->serverIsMac = true;

    // 3. The desktop: its buffer, the formats and the first full frame.
    cl->width = cl->si.framebufferWidth;
    cl->height = cl->si.framebufferHeight;
    clear_messages();
    if (!cl->MallocFrameBuffer(cl) || !SetFormatAndEncodings(cl)) {
        snprintf(error, sizeof error, "%s", last_message());
        reason = "VNC.Reason.HandshakeFailed";
        goto done;
    }
    cl->updateRect.x = cl->updateRect.y = 0;
    cl->updateRect.w = cl->width;
    cl->updateRect.h = cl->height;
    cl->isUpdateRectManagedByLib = TRUE;
    if (!SendFramebufferUpdateRequest(cl, 0, 0, cl->width, cl->height, FALSE)) {
        snprintf(error, sizeof error, "%s", last_message());
        reason = "VNC.Reason.ConnectionLost";
        goto done;
    }
    cl->readTimeout = 0;

    pthread_mutex_lock(&c->lock);
    stopNow = c->stopping;
    c->connected = !stopNow;
    pthread_mutex_unlock(&c->lock);
    if (stopNow) goto done;
    if (c->cb.onConnected)
        c->cb.onConnected(c->ctx, cl->width, cl->height, cl->desktopName ? cl->desktopName : "", c->serverIsMac);

    // 4. The session.
    for (;;) {
        if (is_stopping(c)) break;
        clear_messages();
        if (!send_input(c)) {
            snprintf(error, sizeof error, "%s", last_message());
            reason = "VNC.Reason.ConnectionLost";
            break;
        }
        // At most one picture every 16 ms; what changes in between goes with the next.
        int timeout = 100;
        if (c->dirty) {
            int64_t wait = 16 - (int64_t)(now_ms() - c->lastImageAt);
            if (wait <= 0) deliver_image(c);
            else timeout = (int)wait;
        }
        int ready = wait_for_server(c, timeout);
        if (ready < 0) {
            snprintf(error, sizeof error, "%s", strerror(errno));
            reason = "VNC.Reason.ConnectionLost";
            break;
        }
        if (ready == 0) continue;
        clear_messages();
        if (!HandleRFBServerMessage(cl)) {
            if (!is_stopping(c)) {
                snprintf(error, sizeof error, "%s", last_message());
                reason = "VNC.Reason.ConnectionLost";
            }
            break;
        }
    }

done:;
    bool byUser = is_stopping(c);
    close_connection(c);

    // Nothing of the core may be touched once this is called: the caller frees it.
    void (*onDisconnected)(void *, const char *, const char *) = c->cb.onDisconnected;
    void *ctx = c->ctx;
    if (!onDisconnected) return NULL;
    if (byUser) onDisconnected(ctx, NULL, NULL);
    else onDisconnected(ctx, error[0] ? error : NULL, reason ? reason : "VNC.Reason.ConnectionLost");
    return NULL;
}

// MARK: - Public interface

VNCCore *vnccore_create(const VNCCoreConfig *cfg, VNCCoreCallbacks cb, void *ctx) {
    // Global in LibVNCClient; the same functions for every connection.
    rfbClientLog = vnc_log;
    rfbClientErr = vnc_err;

    VNCCore *c = calloc(1, sizeof *c);
    if (!c) return NULL;
    c->host = dup_or_empty(cfg->host);
    logprivacy_add_server(c->host);
    c->port = cfg->port > 0 ? cfg->port : 5900;
    c->username = dup_or_empty(cfg->username);
    c->password = dup_or_empty(cfg->password);
    c->encodings = dup_or_empty(cfg->encodings);
    c->eightBit = cfg->eightBitColor;
    c->auth = cfg->auth;
    c->anchors = cfg->trustAnchorsFile ? strdup(cfg->trustAnchorsFile) : NULL;
    c->cb = cb;
    c->ctx = ctx;
    c->sock = -1;
    pthread_mutex_init(&c->lock, NULL);
    pthread_cond_init(&c->answered, NULL);
    if (pipe(c->wake) == 0) {
        fcntl(c->wake[0], F_SETFL, O_NONBLOCK);
        fcntl(c->wake[1], F_SETFL, O_NONBLOCK);
        fcntl(c->wake[0], F_SETFD, FD_CLOEXEC);
        fcntl(c->wake[1], F_SETFD, FD_CLOEXEC);
    } else {
        c->wake[0] = c->wake[1] = -1;
    }
    return c;
}

void vnccore_start(VNCCore *c) {
    if (!c) return;
    pthread_mutex_lock(&c->lock);
    bool already = c->started;
    c->started = true;
    pthread_mutex_unlock(&c->lock);
    if (already) return;
    if (c->wake[0] < 0) {
        if (c->cb.onDisconnected) c->cb.onDisconnected(c->ctx, "pipe() failed", "VNC.Reason.HandshakeFailed");
        return;
    }
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    // The decoders keep sizeable buffers on the stack.
    pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
    pthread_t thread;
    int err = pthread_create(&thread, &attr, connection_main, c);
    pthread_attr_destroy(&attr);
    if (err != 0 && c->cb.onDisconnected)
        c->cb.onDisconnected(c->ctx, strerror(err), "VNC.Reason.HandshakeFailed");
}

void vnccore_stop(VNCCore *c) {
    if (!c) return;
    pthread_mutex_lock(&c->lock);
    c->stopping = true;
    // Wakes the thread out of a read in the middle of a message, or a handshake waiting
    // on the server, or on the answer to onLogon.
    if (c->sock >= 0) shutdown(c->sock, SHUT_RDWR);
    pthread_cond_broadcast(&c->answered);
    pthread_mutex_unlock(&c->lock);
    if (c->wake[1] >= 0) wake_thread(c);
}

void vnccore_answer_logon(VNCCore *c, bool allow) {
    if (!c) return;
    pthread_mutex_lock(&c->lock);
    if (c->logon == LOGON_ASKED) {
        c->logon = allow ? LOGON_ALLOWED : LOGON_REFUSED;
        pthread_cond_broadcast(&c->answered);
    }
    pthread_mutex_unlock(&c->lock);
}

void vnccore_free(VNCCore *c) {
    if (!c) return;
    if (c->wake[0] >= 0) close(c->wake[0]);
    if (c->wake[1] >= 0) close(c->wake[1]);
    pthread_mutex_destroy(&c->lock);
    pthread_cond_destroy(&c->answered);
    for (int i = 0; i < c->count; i++) free(c->events[(c->head + i) % QUEUE_SIZE].text);
    if (c->password) memset(c->password, 0, strlen(c->password));
    free(c->host);
    free(c->username);
    free(c->password);
    free(c->encodings);
    free(c->anchors);
    free(c);
}

static void push_event(VNCCore *c, VNCEvent ev) {
    pthread_mutex_lock(&c->lock);
    if (!c->connected || c->stopping) {
        pthread_mutex_unlock(&c->lock);
        free(ev.text);
        return;
    }
    if (c->count > 0) {
        // A newer position with the same buttons replaces one not sent yet, a newer text one
        // that nothing typed or clicked after it could have used.
        VNCEvent *last = &c->events[(c->head + c->count - 1) % QUEUE_SIZE];
        if (last->type == ev.type
            && (ev.type == EV_CLIPBOARD || (ev.type == EV_POINTER && last->c == ev.c))) {
            free(last->text);
            *last = ev;
            pthread_mutex_unlock(&c->lock);
            return;
        }
    }
    bool full = c->count == QUEUE_SIZE;
    if (!full) {
        c->events[(c->head + c->count) % QUEUE_SIZE] = ev;
        c->count++;
    }
    pthread_mutex_unlock(&c->lock);
    if (full) free(ev.text);
    wake_thread(c);
}

void vnccore_pointer(VNCCore *c, int x, int y, int buttonMask) {
    if (!c) return;
    push_event(c, (VNCEvent){ EV_POINTER, x, y, buttonMask, NULL });
}

void vnccore_key(VNCCore *c, uint32_t keysym, bool down) {
    if (!c) return;
    push_event(c, (VNCEvent){ EV_KEY, (int)keysym, down ? 1 : 0, 0, NULL });
}

void vnccore_clipboard(VNCCore *c, const char *utf8) {
    if (!c || !utf8) return;
    char *copy = strdup(utf8);
    if (copy) push_event(c, (VNCEvent){ EV_CLIPBOARD, 0, 0, 0, copy });
}
