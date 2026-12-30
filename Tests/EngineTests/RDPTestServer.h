/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// An RDP server inside the test process, built on FreeRDP's own server library, for the
// engine tests to connect to. It listens on 127.0.0.1, on a port the system picks, speaks TLS
// with a certificate made when it starts, takes any account and paints nothing by itself:
// each test says what it sends (pictures, pointer shapes, a resize, the end of the session)
// and reads back what the client sent. Several sessions may come and go; the calls below act
// on the latest one that reached the desktop. Plain C, without FreeRDP's headers, like
// RDPCore.h.
#ifndef RDPTESTSERVER_H
#define RDPTESTSERVER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RDPTestServer RDPTestServer;

typedef struct {
    /// The server says it is Windows 10 / Server 2016 or later (the second edge actions flag
    /// in its core data). Without it, it looks like an older Windows.
    bool modern;
    /// Every session is hung up on a moment after it reaches the desktop, without a word:
    /// no error info, no disconnect PDU, as a dropped network looks.
    bool hangUpEverySession;
    /// The same, for the first session only.
    bool hangUpFirstSession;
    /// The server offers no TLS, only RDP's own old encryption, which comes without a
    /// certificate. rdptest_drop_tls makes it so later.
    bool noTLS;
} RDPTestServerOptions;

/// Listens and starts accepting. NULL on failure.
RDPTestServer *rdptest_start(RDPTestServerOptions options);
int rdptest_port(const RDPTestServer *server);
/// Hangs up on every session, waits for their threads and frees the server.
void rdptest_free(RDPTestServer *server);
/// From the next connection on the server offers no TLS: how it looks to a client when
/// someone in between answers in its place.
void rdptest_drop_tls(RDPTestServer *server);
/// From the next connection on the server shows another certificate, as after it was installed
/// again, or when another computer answers in its place.
void rdptest_change_certificate(RDPTestServer *server);

// MARK: - What the server saw

/// Connections accepted so far.
int rdptest_connections(RDPTestServer *server);
/// Sessions that reached the desktop so far (Activate, once per session and once more after
/// each resize).
int rdptest_activations(RDPTestServer *server);
/// Waits, polling, until a session is on the desktop. false = none after `seconds`.
bool rdptest_wait_for_desktop(RDPTestServer *server, double seconds);

typedef struct {
    char user[128], domain[128], password[128];   // UTF-8, from the Client Info PDU
    bool automatic;     // the client asked to be logged on with them (INFO_AUTOLOGON)
    int width, height;  // the desktop the client asked for
    uint32_t clientCapabilities;   // earlyCapabilityFlags of its core data (RNS_UD_CS_*)
} RDPTestLogon;

/// What the latest session's client sent to log on, as the server had it when the session
/// reached the desktop. false = no session has got that far yet.
bool rdptest_logon(RDPTestServer *server, RDPTestLogon *out);

enum { RDPTEST_MOUSE = 1, RDPTEST_KEY = 2, RDPTEST_UNICODE = 3 };

typedef struct {
    int kind;
    uint16_t flags;     // as the server decoded them
    uint16_t x, y;      // mouse
    uint16_t code;      // scancode or UTF-16 unit
} RDPTestInput;

/// The input received since the last call, oldest first. Returns how many, at most `max`.
int rdptest_take_input(RDPTestServer *server, RDPTestInput *out, int max);

// MARK: - What the server sends
//
// Each call runs on the session's own thread, since FreeRDP's server side is not made to be
// driven from two at once, and returns once it has run there. false = no session on the
// desktop, or FreeRDP would not send it.

/// Paints `bgra` (B G R A, `width` x `height`, top row first) at x, y as one uncompressed
/// bitmap update. At most 32 x 32 pixels, so it fits one fast-path PDU.
bool rdptest_paint(RDPTestServer *server, int x, int y, int width, int height, const uint8_t *bgra);
/// A new 32-bit pointer shape (B G R A with straight alpha, top row first), kept in the
/// client's pointer cache at `cacheIndex` and shown.
bool rdptest_pointer(RDPTestServer *server, int cacheIndex, int width, int height,
                     int hotX, int hotY, const uint8_t *bgra);
/// Shows the shape kept at `cacheIndex` again.
bool rdptest_cached_pointer(RDPTestServer *server, int cacheIndex);
/// The system pointer: hidden, or the default arrow.
bool rdptest_system_pointer(RDPTestServer *server, bool hidden);
/// Changes the desktop size, as a server does when its resolution changes.
bool rdptest_resize(RDPTestServer *server, int width, int height);
/// Says who is logged on and hands out the cookie a dropped session is picked up again with,
/// as Windows does after the logon (Save Session Info).
bool rdptest_save_session(RDPTestServer *server, const char *user, const char *domain,
                          uint32_t sessionId, const uint8_t cookie[16]);
/// Sends the client on to a server of the farm, which is this one again, with the account to
/// use there.
bool rdptest_redirect(RDPTestServer *server, const char *user, const char *domain);
/// Ends the session as Windows does: Deactivate All, the error info when not 0
/// (ERRINFO_*), then the disconnect PDU.
bool rdptest_end(RDPTestServer *server, uint32_t errorInfo);
/// Hangs up without a word.
bool rdptest_hang_up(RDPTestServer *server);

#ifdef __cplusplus
}
#endif

#endif
