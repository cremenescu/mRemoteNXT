/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#include "RDPTestServer.h"

#include <freerdp/freerdp.h>
#include <freerdp/listener.h>
#include <freerdp/peer.h>
#include <freerdp/update.h>
#include <freerdp/pointer.h>
#include <freerdp/redirection.h>
#include <freerdp/session.h>
#include <freerdp/input.h>
#include <freerdp/settings.h>
#include <freerdp/crypto/certificate.h>
#include <freerdp/crypto/privatekey.h>
#include <winpr/string.h>
#include <winpr/synch.h>

#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

// How long a session stays after the server ended it, for the client to read the last PDUs
// and hang up first: closing on unread data would reset the connection under them.
#define END_GRACE_MS 2000
// The moment after reaching the desktop when the hang-up options take effect, so the client
// is through its own side of the connection sequence by then.
#define HANG_UP_AFTER_MS 100
#define MAX_INPUT 1024

typedef enum {
    ACT_PAINT = 1, ACT_POINTER, ACT_CACHED_POINTER, ACT_SYSTEM_POINTER, ACT_RESIZE, ACT_SAVE_SESSION,
    ACT_REDIRECT, ACT_END, ACT_HANG_UP,
} ActionKind;

typedef struct Session Session;

// Something the test asked the live session to send, run on that session's thread.
typedef struct {
    ActionKind kind;
    int x, y, width, height;
    int cacheIndex, hotX, hotY;
    bool hidden;
    uint32_t errorInfo;
    const uint8_t *pixels;      // the caller's, valid while it waits, like the three below
    const char *user, *domain;
    const uint8_t *cookie;
    uint32_t sessionId;
    Session *target;
    atomic_int state;           // 0 = not run yet, 1 = sent, -1 = failed
} Action;

struct Session {
    RDPTestServer *server;
    freerdp_peer *peer;
    pthread_t thread;
    bool started;               // the thread was created
    atomic_bool finished;
    int index;                  // 1 = the first connection
    uint64_t hangUpAt;          // ms, 0 = not planned; the session's own thread only
    uint64_t endedAt;           // ms, 0 = still going; the session's own thread only
    bool activated;             // reached the desktop at least once; the session's own thread only
    Session *next;
};

// FreeRDP allocates ContextSize bytes and hands them out as the rdpContext.
typedef struct {
    rdpContext base;
    Session *session;
} PeerContext;

struct RDPTestServer {
    RDPTestServerOptions options;
    int port;
    freerdp_listener *listener;
    pthread_t listenerThread;
    atomic_bool stopping;
    atomic_bool listenerFinished;
    atomic_bool noTLS;              // for the connections from now on
    atomic_bool otherCertificate;   // the same

    pthread_mutex_t lock;       // everything below
    Session *sessions;          // every one, newest first
    Session *live;              // the latest on the desktop, NULL once it ended
    int connections, activations;
    bool hasLogon;
    RDPTestLogon logon;
    RDPTestInput input[MAX_INPUT];
    int inputCount;
    Action *pending;
};

static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000 + (uint64_t)ts.tv_nsec / 1000000;
}

static Session *session_of(rdpContext *context) { return ((PeerContext *)context)->session; }

// MARK: - The certificate

static char *bio_text(BIO *bio) {
    char *data = NULL;
    long n = BIO_get_mem_data(bio, &data);
    if (n <= 0) return NULL;
    char *text = malloc((size_t)n + 1);
    if (!text) return NULL;
    memcpy(text, data, (size_t)n);
    text[n] = '\0';
    return text;
}

static char *gCertificatePem[2], *gKeyPem[2];   // the second is for rdptest_change_certificate

// A self-signed RSA certificate for localhost.
static void make_certificate(char **certificatePem, char **keyPem) {
    EVP_PKEY *key = EVP_RSA_gen(2048);
    X509 *cert = X509_new();
    // A name of its own, set as both subject and issuer: OpenSSL 4 hands out the
    // certificate's own names read-only.
    X509_NAME *name = X509_NAME_new();
    BIO *certBio = BIO_new(BIO_s_mem()), *keyBio = BIO_new(BIO_s_mem());
    if (key && cert && name && certBio && keyBio && X509_set_version(cert, 2) &&
        ASN1_INTEGER_set(X509_get_serialNumber(cert), 1) &&
        X509_gmtime_adj(X509_getm_notBefore(cert), -3600) &&
        X509_gmtime_adj(X509_getm_notAfter(cert), 24 * 3600) && X509_set_pubkey(cert, key) &&
        X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char *)"localhost", -1, -1, 0) &&
        X509_set_subject_name(cert, name) && X509_set_issuer_name(cert, name) &&
        X509_sign(cert, key, EVP_sha256()) > 0 && PEM_write_bio_X509(certBio, cert) &&
        PEM_write_bio_PrivateKey(keyBio, key, NULL, NULL, 0, NULL, NULL)) {
        *certificatePem = bio_text(certBio);
        *keyPem = bio_text(keyBio);
    }
    BIO_free(certBio);
    BIO_free(keyBio);
    X509_NAME_free(name);
    X509_free(cert);
    EVP_PKEY_free(key);
}

// Once per test run: nothing is read from or written to disk.
static void make_certificates(void) {
    for (int i = 0; i < 2; i++) make_certificate(&gCertificatePem[i], &gKeyPem[i]);
}

// MARK: - What the client sends

static void record_input(rdpInput *input, int kind, UINT16 flags, UINT16 x, UINT16 y, UINT16 code) {
    RDPTestServer *server = session_of(input->context)->server;
    pthread_mutex_lock(&server->lock);
    if (server->inputCount < MAX_INPUT)
        server->input[server->inputCount++] = (RDPTestInput){ kind, flags, x, y, code };
    pthread_mutex_unlock(&server->lock);
}

static BOOL on_mouse(rdpInput *input, UINT16 flags, UINT16 x, UINT16 y) {
    record_input(input, RDPTEST_MOUSE, flags, x, y, 0);
    return TRUE;
}

static BOOL on_key(rdpInput *input, UINT16 flags, UINT8 code) {
    record_input(input, RDPTEST_KEY, flags, 0, 0, code);
    return TRUE;
}

static BOOL on_unicode(rdpInput *input, UINT16 flags, UINT16 code) {
    record_input(input, RDPTEST_UNICODE, flags, 0, 0, code);
    return TRUE;
}

static BOOL on_synchronize(rdpInput *input, UINT32 flags) {
    (void)input; (void)flags;
    return TRUE;
}

static BOOL on_extended_mouse(rdpInput *input, UINT16 flags, UINT16 x, UINT16 y) {
    (void)input; (void)flags; (void)x; (void)y;
    return TRUE;
}

// MARK: - The connection sequence

// Called with the identity NLA established, and with an empty one over plain TLS, where the
// logon only arrives later, in the Client Info PDU: what it said is read from the settings
// once the session is on the desktop.
static BOOL on_logon(freerdp_peer *peer, const SEC_WINNT_AUTH_IDENTITY *identity, BOOL automatic) {
    (void)peer; (void)identity; (void)automatic;
    return TRUE;
}

static void copy_setting(rdpSettings *settings, FreeRDP_Settings_Keys_String key, char *out, size_t size) {
    const char *value = freerdp_settings_get_string(settings, key);
    strlcpy(out, value ? value : "", size);
}

static BOOL on_capabilities(freerdp_peer *peer) { (void)peer; return TRUE; }

static BOOL on_post_connect(freerdp_peer *peer) { (void)peer; return TRUE; }

static BOOL on_activate(freerdp_peer *peer) {
    Session *session = session_of(peer->context);
    RDPTestServer *server = session->server;
    RDPTestLogon logon = {0};
    const bool first = !session->activated;
    if (first) {
        rdpSettings *settings = peer->context->settings;
        copy_setting(settings, FreeRDP_Username, logon.user, sizeof logon.user);
        copy_setting(settings, FreeRDP_Domain, logon.domain, sizeof logon.domain);
        copy_setting(settings, FreeRDP_Password, logon.password, sizeof logon.password);
        logon.automatic = freerdp_settings_get_bool(settings, FreeRDP_AutoLogonEnabled);
        logon.width = (int)freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth);
        logon.height = (int)freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight);
        logon.clientCapabilities = freerdp_settings_get_uint32(settings, FreeRDP_EarlyCapabilityFlags);
        session->activated = true;
    }
    pthread_mutex_lock(&server->lock);
    server->activations++;
    server->live = session;
    if (first) {
        server->logon = logon;
        server->hasLogon = true;
    }
    pthread_mutex_unlock(&server->lock);
    if (session->hangUpAt == 0 &&
        (server->options.hangUpEverySession || (server->options.hangUpFirstSession && session->index == 1)))
        session->hangUpAt = now_ms() + HANG_UP_AFTER_MS;
    return TRUE;
}

// MARK: - What the server sends

static bool send_bitmap(rdpContext *context, const Action *a) {
    const size_t stride = (size_t)a->width * 4;
    BYTE *rows = malloc(stride * (size_t)a->height);
    if (!rows) return false;
    // Uncompressed bitmap data runs bottom-up (MS-RDPBCGR 2.2.9.1.1.3.1.2.2).
    for (int row = 0; row < a->height; row++)
        memcpy(rows + (size_t)(a->height - 1 - row) * stride, a->pixels + (size_t)row * stride, stride);
    BITMAP_DATA data = {
        .destLeft = (UINT32)a->x, .destTop = (UINT32)a->y,
        .destRight = (UINT32)(a->x + a->width - 1), .destBottom = (UINT32)(a->y + a->height - 1),
        .width = (UINT32)a->width, .height = (UINT32)a->height, .bitsPerPixel = 32,
        .bitmapLength = (UINT32)(stride * (size_t)a->height), .bitmapDataStream = rows,
        .compressed = FALSE,
    };
    BITMAP_UPDATE update = { .number = 1, .rectangles = &data, .skipCompression = TRUE };
    const BOOL ok = context->update->BitmapUpdate(context, &update);
    free(rows);
    return ok;
}

static bool send_pointer(rdpContext *context, const Action *a) {
    const size_t xorStride = (size_t)a->width * 4;
    size_t andStride = ((size_t)a->width + 7) / 8;
    andStride += andStride % 2;   // AND mask rows are padded to a 2-byte boundary
    BYTE *xorMask = malloc(xorStride * (size_t)a->height);
    BYTE *andMask = calloc(andStride * (size_t)a->height, 1);   // all clear: the colours as they are
    bool ok = false;
    if (xorMask && andMask) {
        // Bottom-up, as bitmaps are.
        for (int row = 0; row < a->height; row++)
            memcpy(xorMask + (size_t)(a->height - 1 - row) * xorStride, a->pixels + (size_t)row * xorStride,
                   xorStride);
        POINTER_NEW_UPDATE update = {
            .xorBpp = 32,
            .colorPtrAttr = {
                .cacheIndex = (UINT16)a->cacheIndex, .hotSpotX = (UINT16)a->hotX, .hotSpotY = (UINT16)a->hotY,
                .width = (UINT16)a->width, .height = (UINT16)a->height,
                .lengthAndMask = (UINT16)(andStride * (size_t)a->height),
                .lengthXorMask = (UINT16)(xorStride * (size_t)a->height),
                .xorMaskData = xorMask, .andMaskData = andMask,
            },
        };
        ok = context->update->pointer->PointerNew(context, &update);
    }
    free(xorMask);
    free(andMask);
    return ok;
}

static bool send_session_info(rdpContext *context, const Action *a) {
    char user[128], domain[128];   // the library's struct wants them writable
    strlcpy(user, a->user, sizeof user);
    strlcpy(domain, a->domain, sizeof domain);
    const logon_info who = { .sessionId = a->sessionId, .username = user, .domain = domain };
    logon_info_ex more = { .haveCookie = TRUE, .LogonId = a->sessionId };
    memcpy(more.ArcRandomBits, a->cookie, sizeof more.ArcRandomBits);
    rdpUpdate *update = context->update;
    return update->SaveSessionInfo(context, INFO_TYPE_LOGON_LONG, &who) &&
           update->SaveSessionInfo(context, INFO_TYPE_LOGON_EXTENDED_INF, &more);
}

static bool send_redirection(freerdp_peer *peer, const Action *a) {
    rdpRedirection *to = redirection_new();
    // Without an address in it the client comes back to the one it has.
    const bool ok = to && redirection_set_flags(to, LB_USERNAME | LB_DOMAIN) &&
                    redirection_set_string_option(to, LB_USERNAME, a->user) &&
                    redirection_set_string_option(to, LB_DOMAIN, a->domain) &&
                    peer->SendServerRedirection(peer, to);
    redirection_free(to);
    return ok;
}

// Takes the action waiting for this session, if any, and runs it. Returns true when the
// session is to end at once (hung up).
static bool run_pending(Session *session) {
    RDPTestServer *server = session->server;
    pthread_mutex_lock(&server->lock);
    Action *a = server->pending;
    if (a && a->target == session) server->pending = NULL;
    else a = NULL;
    pthread_mutex_unlock(&server->lock);
    if (!a) return false;

    rdpContext *context = session->peer->context;
    bool ok = false, hangUp = false;
    switch (a->kind) {
    case ACT_PAINT:
        ok = send_bitmap(context, a);
        break;
    case ACT_POINTER:
        ok = send_pointer(context, a);
        break;
    case ACT_CACHED_POINTER: {
        const POINTER_CACHED_UPDATE update = { .cacheIndex = (UINT32)a->cacheIndex };
        ok = context->update->pointer->PointerCached(context, &update);
        break;
    }
    case ACT_SYSTEM_POINTER: {
        const POINTER_SYSTEM_UPDATE update = { .type = a->hidden ? SYSPTR_NULL : SYSPTR_DEFAULT };
        ok = context->update->pointer->PointerSystem(context, &update);
        break;
    }
    case ACT_RESIZE:
        // The client drops what comes before it has taken the new size. on_activate says when it has.
        pthread_mutex_lock(&server->lock);
        if (server->live == session) server->live = NULL;
        pthread_mutex_unlock(&server->lock);
        ok = freerdp_settings_set_uint32(context->settings, FreeRDP_DesktopWidth, (UINT32)a->width) &&
             freerdp_settings_set_uint32(context->settings, FreeRDP_DesktopHeight, (UINT32)a->height) &&
             context->update->DesktopResize(context);
        break;
    case ACT_SAVE_SESSION:
        ok = send_session_info(context, a);
        break;
    case ACT_REDIRECT:
        ok = send_redirection(session->peer, a);
        break;
    case ACT_END:
        if (a->errorInfo) freerdp_set_error_info(context->rdp, a->errorInfo);
        ok = session->peer->Close(session->peer);
        session->endedAt = now_ms();
        pthread_mutex_lock(&server->lock);
        if (server->live == session) server->live = NULL;
        pthread_mutex_unlock(&server->lock);
        break;
    case ACT_HANG_UP:
        ok = true;
        hangUp = true;
        break;
    }
    atomic_store(&a->state, ok ? 1 : -1);
    return hangUp;
}

// MARK: - A session

static void *session_main(void *arg) {
    Session *session = arg;
    RDPTestServer *server = session->server;
    freerdp_peer *peer = session->peer;
    bool initialized = false;

    peer->ContextSize = sizeof(PeerContext);
    if (freerdp_peer_context_new(peer)) {
        ((PeerContext *)peer->context)->session = session;
        rdpSettings *settings = peer->context->settings;
        const int shown = atomic_load(&server->otherCertificate) ? 1 : 0;
        rdpCertificate *certificate = freerdp_certificate_new_from_pem(gCertificatePem[shown]);
        rdpPrivateKey *key = freerdp_key_new_from_pem(gKeyPem[shown]);
        // The settings own them from here.
        const bool keys = certificate && key &&
                          freerdp_settings_set_pointer_len(settings, FreeRDP_RdpServerCertificate, certificate, 1) &&
                          freerdp_settings_set_pointer_len(settings, FreeRDP_RdpServerRsaKey, key, 1);
        if (!keys) {
            freerdp_certificate_free(certificate);
            freerdp_key_free(key);
        }
        // TLS only, as a Windows host without NLA: the client's logon arrives in the Client
        // Info PDU, where the server can see it. Without TLS it arrives there too, under RDP's
        // own old encryption. Like Windows, it says why a session ended to any client whose
        // core data asks for it (RNS_UD_CS_SUPPORT_ERRINFO_PDU). NLA's extended form
        // (HYBRID_EX) is turned off on its own: FreeRDP 3.34's server picks it whenever the
        // client offers it, even with NLA off, and then fails the logon.
        const BOOL noTLS = atomic_load(&server->noTLS) ? TRUE : FALSE;
        if (keys && freerdp_settings_set_bool(settings, FreeRDP_RdpSecurity, noTLS) &&
            freerdp_settings_set_bool(settings, FreeRDP_SupportErrorInfoPdu, TRUE) &&
            freerdp_settings_set_bool(settings, FreeRDP_TlsSecurity, !noTLS) &&
            freerdp_settings_set_bool(settings, FreeRDP_NlaSecurity, FALSE) &&
            freerdp_settings_set_bool(settings, FreeRDP_ExtSecurity, FALSE) &&
            freerdp_settings_set_bool(settings, FreeRDP_SupportEdgeActionV1, server->options.modern) &&
            freerdp_settings_set_bool(settings, FreeRDP_SupportEdgeActionV2, server->options.modern) &&
            freerdp_settings_set_uint32(settings, FreeRDP_ColorDepth, 32)) {
            peer->Capabilities = on_capabilities;
            peer->PostConnect = on_post_connect;
            peer->Activate = on_activate;
            peer->Logon = on_logon;
            rdpInput *input = peer->context->input;
            input->MouseEvent = on_mouse;
            input->KeyboardEvent = on_key;
            input->UnicodeKeyboardEvent = on_unicode;
            input->SynchronizeEvent = on_synchronize;
            input->ExtendedMouseEvent = on_extended_mouse;
            initialized = peer->Initialize(peer);
        }
    }

    while (initialized && !atomic_load(&server->stopping)) {
        HANDLE handles[32];
        const DWORD count = peer->GetEventHandles(peer, handles, 32);
        if (count == 0) break;
        if (WaitForMultipleObjects(count, handles, FALSE, 20) == WAIT_FAILED) break;
        if (!peer->CheckFileDescriptor(peer)) break;   // the client hung up, or broke the protocol
        if (run_pending(session)) break;
        const uint64_t now = now_ms();
        if (session->hangUpAt && now >= session->hangUpAt) break;
        if (session->endedAt && now >= session->endedAt + END_GRACE_MS) break;
    }

    pthread_mutex_lock(&server->lock);
    if (server->live == session) server->live = NULL;
    pthread_mutex_unlock(&server->lock);
    if (peer->context) {
        if (initialized) peer->Disconnect(peer);
        freerdp_peer_context_free(peer);
    }
    freerdp_peer_free(peer);
    session->peer = NULL;
    atomic_store(&session->finished, true);
    return NULL;
}

static BOOL on_peer_accepted(freerdp_listener *listener, freerdp_peer *peer) {
    RDPTestServer *server = listener->info;
    if (atomic_load(&server->stopping)) return FALSE;   // FreeRDP frees the peer
    Session *session = calloc(1, sizeof *session);
    if (!session) return FALSE;
    session->server = server;
    session->peer = peer;
    int one = 1;
    setsockopt(peer->sockfd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);

    pthread_mutex_lock(&server->lock);
    session->index = ++server->connections;
    session->next = server->sessions;
    server->sessions = session;
    session->started = pthread_create(&session->thread, NULL, session_main, session) == 0;
    if (!session->started) {
        session->peer = NULL;   // FreeRDP frees it on FALSE
        atomic_store(&session->finished, true);
    }
    pthread_mutex_unlock(&server->lock);
    return session->started ? TRUE : FALSE;
}

static void *listener_main(void *arg) {
    RDPTestServer *server = arg;
    freerdp_listener *listener = server->listener;
    while (!atomic_load(&server->stopping)) {
        HANDLE handles[32];
        const DWORD count = listener->GetEventHandles(listener, handles, 32);
        if (count == 0) break;
        if (WaitForMultipleObjects(count, handles, FALSE, 50) == WAIT_FAILED) break;
        if (!listener->CheckFileDescriptor(listener)) break;
    }
    atomic_store(&server->listenerFinished, true);
    return NULL;
}

// MARK: - Starting and stopping

RDPTestServer *rdptest_start(RDPTestServerOptions options) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, make_certificates);
    for (int i = 0; i < 2; i++) if (!gCertificatePem[i] || !gKeyPem[i]) return NULL;

    RDPTestServer *server = calloc(1, sizeof *server);
    if (!server) return NULL;
    server->options = options;
    atomic_init(&server->noTLS, options.noTLS);
    atomic_init(&server->otherCertificate, false);
    pthread_mutex_init(&server->lock, NULL);

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in addr = { .sin_len = sizeof addr, .sin_family = AF_INET };
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t length = sizeof addr;
    if (fd < 0 || bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0 || listen(fd, 16) != 0 ||
        getsockname(fd, (struct sockaddr *)&addr, &length) != 0) {
        if (fd >= 0) close(fd);
        pthread_mutex_destroy(&server->lock);
        free(server);
        return NULL;
    }
    server->port = ntohs(addr.sin_port);

    server->listener = freerdp_listener_new();
    if (!server->listener) {
        close(fd);
        pthread_mutex_destroy(&server->lock);
        free(server);
        return NULL;
    }
    server->listener->info = server;
    server->listener->PeerAccepted = on_peer_accepted;
    // The listener owns the socket from here, and closes it in Close.
    if (!server->listener->OpenFromSocket(server->listener, fd)) {
        close(fd);
        freerdp_listener_free(server->listener);
        pthread_mutex_destroy(&server->lock);
        free(server);
        return NULL;
    }
    if (pthread_create(&server->listenerThread, NULL, listener_main, server) != 0) {
        server->listener->Close(server->listener);
        freerdp_listener_free(server->listener);
        pthread_mutex_destroy(&server->lock);
        free(server);
        return NULL;
    }
    return server;
}

int rdptest_port(const RDPTestServer *server) { return server->port; }

void rdptest_drop_tls(RDPTestServer *server) { atomic_store(&server->noTLS, true); }
void rdptest_change_certificate(RDPTestServer *server) { atomic_store(&server->otherCertificate, true); }

static void poll_until(atomic_bool *flag, double seconds) {
    const uint64_t deadline = now_ms() + (uint64_t)(seconds * 1000);
    while (!atomic_load(flag) && now_ms() < deadline) usleep(2000);
}

void rdptest_free(RDPTestServer *server) {
    if (!server) return;
    atomic_store(&server->stopping, true);
    // Polled rather than joined straight away: these threads run at a lower QoS than the
    // test's, and a test blocked on them is reported as a priority inversion.
    poll_until(&server->listenerFinished, 10);
    if (!atomic_load(&server->listenerFinished)) return;   // stuck: leaked, not freed under it
    pthread_join(server->listenerThread, NULL);
    server->listener->Close(server->listener);
    freerdp_listener_free(server->listener);

    // No new session can start now. The running ones leave their loops within one turn.
    bool all = true;
    for (Session *s = server->sessions; s; s = s->next) {
        if (!s->started) continue;
        poll_until(&s->finished, 10);
        if (!atomic_load(&s->finished)) all = false;
    }
    if (!all) return;
    Session *s = server->sessions;
    while (s) {
        Session *next = s->next;
        if (s->started) pthread_join(s->thread, NULL);
        free(s);
        s = next;
    }
    pthread_mutex_destroy(&server->lock);
    free(server);
}

// MARK: - What the server saw

int rdptest_connections(RDPTestServer *server) {
    pthread_mutex_lock(&server->lock);
    const int n = server->connections;
    pthread_mutex_unlock(&server->lock);
    return n;
}

int rdptest_activations(RDPTestServer *server) {
    pthread_mutex_lock(&server->lock);
    const int n = server->activations;
    pthread_mutex_unlock(&server->lock);
    return n;
}

bool rdptest_wait_for_desktop(RDPTestServer *server, double seconds) {
    const uint64_t deadline = now_ms() + (uint64_t)(seconds * 1000);
    for (;;) {
        pthread_mutex_lock(&server->lock);
        const bool live = server->live != NULL;
        pthread_mutex_unlock(&server->lock);
        if (live) return true;
        if (now_ms() >= deadline) return false;
        usleep(2000);
    }
}

bool rdptest_logon(RDPTestServer *server, RDPTestLogon *out) {
    pthread_mutex_lock(&server->lock);
    const bool has = server->hasLogon;
    if (has) *out = server->logon;
    pthread_mutex_unlock(&server->lock);
    return has;
}

int rdptest_take_input(RDPTestServer *server, RDPTestInput *out, int max) {
    pthread_mutex_lock(&server->lock);
    const int n = server->inputCount < max ? server->inputCount : max;
    memcpy(out, server->input, sizeof(RDPTestInput) * (size_t)n);
    memmove(server->input, server->input + n, sizeof(RDPTestInput) * (size_t)(server->inputCount - n));
    server->inputCount -= n;
    pthread_mutex_unlock(&server->lock);
    return n;
}

// MARK: - What the server sends

// Hands the action to the live session's thread and waits, polling, until it ran there.
static bool post(RDPTestServer *server, Action *a) {
    atomic_store(&a->state, 0);
    pthread_mutex_lock(&server->lock);
    a->target = server->live;
    const bool posted = a->target != NULL && server->pending == NULL;
    if (posted) server->pending = a;
    pthread_mutex_unlock(&server->lock);
    if (!posted) return false;

    const uint64_t deadline = now_ms() + 10000;
    for (;;) {
        const int state = atomic_load(&a->state);
        if (state != 0) return state > 0;
        pthread_mutex_lock(&server->lock);
        // Still waiting to be taken: withdrawn when its session is gone or time is up. Once
        // taken, it always gets its state.
        const bool withdraw = server->pending == a && (atomic_load(&a->target->finished) || now_ms() >= deadline);
        if (withdraw) server->pending = NULL;
        pthread_mutex_unlock(&server->lock);
        if (withdraw) return false;
        usleep(2000);
    }
}

bool rdptest_paint(RDPTestServer *server, int x, int y, int width, int height, const uint8_t *bgra) {
    if (width <= 0 || height <= 0 || width > 32 || height > 32 || !bgra) return false;
    Action a = { .kind = ACT_PAINT, .x = x, .y = y, .width = width, .height = height, .pixels = bgra };
    return post(server, &a);
}

bool rdptest_pointer(RDPTestServer *server, int cacheIndex, int width, int height, int hotX, int hotY,
                     const uint8_t *bgra) {
    if (width <= 0 || height <= 0 || width > 96 || height > 96 || !bgra) return false;
    Action a = { .kind = ACT_POINTER, .cacheIndex = cacheIndex, .width = width, .height = height,
                 .hotX = hotX, .hotY = hotY, .pixels = bgra };
    return post(server, &a);
}

bool rdptest_cached_pointer(RDPTestServer *server, int cacheIndex) {
    Action a = { .kind = ACT_CACHED_POINTER, .cacheIndex = cacheIndex };
    return post(server, &a);
}

bool rdptest_system_pointer(RDPTestServer *server, bool hidden) {
    Action a = { .kind = ACT_SYSTEM_POINTER, .hidden = hidden };
    return post(server, &a);
}

bool rdptest_resize(RDPTestServer *server, int width, int height) {
    Action a = { .kind = ACT_RESIZE, .width = width, .height = height };
    return post(server, &a);
}

bool rdptest_save_session(RDPTestServer *server, const char *user, const char *domain,
                          uint32_t sessionId, const uint8_t cookie[16]) {
    Action a = { .kind = ACT_SAVE_SESSION, .user = user, .domain = domain, .sessionId = sessionId,
                 .cookie = cookie };
    return post(server, &a);
}

bool rdptest_redirect(RDPTestServer *server, const char *user, const char *domain) {
    Action a = { .kind = ACT_REDIRECT, .user = user, .domain = domain };
    return post(server, &a);
}

bool rdptest_end(RDPTestServer *server, uint32_t errorInfo) {
    Action a = { .kind = ACT_END, .errorInfo = errorInfo };
    return post(server, &a);
}

bool rdptest_hang_up(RDPTestServer *server) {
    Action a = { .kind = ACT_HANG_UP };
    return post(server, &a);
}
