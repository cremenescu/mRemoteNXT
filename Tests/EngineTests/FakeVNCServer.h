/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// A VNC (RFB) server for the engine tests, written from the protocol (RFC 6143) and not from
// LibVNCClient, so the client is checked against what a server expects rather than against
// itself. It listens on 127.0.0.1, on a port the system picks, takes one client and runs a
// scenario on its own thread: each test spells out, step by step, what the server does.
// Every read gives up after a few seconds, so a client that goes quiet fails the test
// instead of hanging it.
#ifndef FAKEVNCSERVER_H
#define FAKEVNCSERVER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FakeVNC FakeVNC;
typedef void (*FakeVNCScenario)(FakeVNC *server, void *ctx);

/// Listens and starts the thread, which runs the scenario once a client is in. NULL on failure.
FakeVNC *fakevnc_start(FakeVNCScenario scenario, void *ctx);
int fakevnc_port(const FakeVNC *server);
/// Waits for the scenario to return. false = still running after `seconds`.
bool fakevnc_wait(FakeVNC *server, double seconds);
/// Closes the sockets, waits for the thread and frees the server.
void fakevnc_free(FakeVNC *server);

// MARK: - Inside a scenario

bool fakevnc_send(FakeVNC *s, const void *bytes, size_t n);
bool fakevnc_recv(FakeVNC *s, void *bytes, size_t n);
/// Waits until the client closes the connection. Returns how many bytes it sent before
/// closing, or -1 if it was still open after `seconds`.
long fakevnc_wait_for_close(FakeVNC *s, double seconds);
/// Hangs up on the client; over TLS, with TLS's own goodbye first.
void fakevnc_close_client(FakeVNC *s);
/// Done with this client: waits for another one. false = none connected within `seconds`.
bool fakevnc_next_client(FakeVNC *s, double seconds);

/// Sends the server's 12-byte version string and reads the client's.
bool fakevnc_version(FakeVNC *s, const char *serverVersion, char clientVersion[13]);
/// RFB 3.7 and later: offers the security types and reads the one the client picks.
bool fakevnc_offer(FakeVNC *s, const uint8_t *types, int count, uint8_t *chosen);
/// RFB 3.7 and later: offers no security type at all, with the reason why.
bool fakevnc_refuse(FakeVNC *s, const char *reason);
/// VeNCrypt, once the client has picked it (security type 19): offers `kinds` and reads the one
/// the client picks. The kinds with TLS start it: 257-259 without a certificate, 260-262 with
/// fakevnc_write_certificate's.
bool fakevnc_vencrypt(FakeVNC *s, const uint32_t *kinds, int count, uint32_t *chosen);
/// TLS from here on: everything above and below goes through it.
bool fakevnc_start_tls(FakeVNC *s, bool certificate);
/// Writes a certificate to a file, as PEM: the one of these servers, self-signed, for
/// 127.0.0.1, made once a run; or one like it that is not theirs.
bool fakevnc_write_certificate(const char *path, bool theirs);
/// SecurityResult. A failure carries a reason, as RFB 3.8 does.
bool fakevnc_security_result(FakeVNC *s, bool ok, const char *reason);
/// Reads ClientInit (the shared flag) and sends ServerInit. The server's own pixel format is
/// 32-bit true colour, little-endian, red in bits 16-23, green 8-15, blue 0-7.
bool fakevnc_init(FakeVNC *s, int width, int height, const char *name, uint8_t *shared);

typedef struct {
    uint8_t bitsPerPixel, depth, bigEndian, trueColour;
    uint16_t redMax, greenMax, blueMax;
    uint8_t redShift, greenShift, blueShift;
} FakeVNCPixelFormat;

enum {
    FAKEVNC_SET_PIXEL_FORMAT = 0,
    FAKEVNC_SET_ENCODINGS = 2,
    FAKEVNC_UPDATE_REQUEST = 3,
    FAKEVNC_KEY = 4,
    FAKEVNC_POINTER = 5,
    FAKEVNC_CUT_TEXT = 6,
};

typedef struct {
    int type;
    FakeVNCPixelFormat format;            // SetPixelFormat
    int32_t encodings[64];                // SetEncodings, in the client's order of preference
    int encodingCount;
    bool incremental;                     // FramebufferUpdateRequest
    uint16_t x, y, w, h;
    bool down;                            // KeyEvent
    uint32_t key;
    uint8_t mask;                         // PointerEvent
    uint16_t px, py;
    char text[1024];                      // ClientCutText: the bytes as sent, NUL added
    uint32_t textLength;
} FakeVNCMessage;

/// The client's next message. A SetPixelFormat also becomes the format of every pixel sent
/// from then on.
bool fakevnc_next(FakeVNC *s, FakeVNCMessage *m);
/// Reads on until a message of `type` arrives; the ones before it still take effect.
bool fakevnc_next_of_type(FakeVNC *s, int type, FakeVNCMessage *m);
/// The pixel format the client asked for (the server's own until it asks).
FakeVNCPixelFormat fakevnc_client_format(const FakeVNC *s);

/// A FramebufferUpdate with one Raw rectangle. Pixels are 0xRRGGBB, sent in the client's format.
bool fakevnc_send_raw(FakeVNC *s, int x, int y, int w, int h, const uint32_t *rgb);
/// A FramebufferUpdate carrying a RichCursor shape: w*h pixels (0xRRGGBB) and a bitmask, one
/// bit per pixel, most significant first, each row padded to whole bytes.
bool fakevnc_send_cursor(FakeVNC *s, int hotX, int hotY, int w, int h,
                         const uint32_t *rgb, const uint8_t *mask);
/// ServerCutText: the bytes go as they are (Latin-1 in the classic message).
bool fakevnc_send_cut_text(FakeVNC *s, const char *bytes, size_t n);

#ifdef __cplusplus
}
#endif

#endif
