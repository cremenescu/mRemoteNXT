/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// Pure C interface over LibVNCClient. One connection = one thread that owns the socket:
// everything the server is sent, input included, goes out from that thread, so writes
// never interleave and a TLS session is never written from two threads at once.
#ifndef VNCCORE_H
#define VNCCORE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VNCCore VNCCore;

typedef struct {
    /// The handshake is done and the first full frame has been asked for. serverIsMac:
    /// the server is Apple's (Screen Sharing / Remote Management), told by the protocol
    /// version it announces (3.889) or by the Apple logon it took.
    void (*onConnected)(void *ctx, int width, int height, const char *desktopName, bool serverIsMac);
    /// The whole desktop, 32 bits per pixel, B G R and a byte to ignore, top row first.
    /// Valid only during the callback: the consumer copies it synchronously.
    void (*onImage)(void *ctx, const uint8_t *bgrx, int width, int height, int stride);
    /// The remote pointer changed shape: premultiplied BGRA, width*height pixels, valid
    /// only during the callback. hotX/hotY = the click point inside it.
    void (*onCursorShape)(void *ctx, const uint8_t *bgra, int width, int height, int hotX, int hotY);
    /// The server's clipboard, as UTF-8.
    void (*onClipboardText)(void *ctx, const char *utf8);
    /// Called exactly once, last: nothing else is called after it, and the thread is gone
    /// by the time it returns. error == NULL and reasonKey == NULL => closed by the user.
    /// reasonKey, when known, names a localized explanation ("VNC.Reason.*"); error is
    /// LibVNCClient's own wording of what went wrong.
    void (*onDisconnected)(void *ctx, const char *error, const char *reasonKey);
    /// Asked before anything made from the password goes to the server: the connection waits
    /// for vnccore_answer_logon, which may be called from here or later, from any thread.
    /// verified: the server has proved who it is, with a certificate checked against
    /// trustAnchorsFile. passwordSent: this logon hands the server the password itself; the
    /// classic VNC one only an answer worked out from it. NULL = as if refused for a server
    /// that is not verified and would get the password, allowed for any other.
    /// A server that hung up before a yes is connected to once more, and asked about again.
    void (*onLogon)(void *ctx, bool verified, bool passwordSent);
} VNCCoreCallbacks;

/// Logon types a connection may use. Which one the server gets is the server's choice,
/// among those offered by both sides.
enum {
    VNCCORE_AUTH_VNC = 0,      // none, VNC password, Apple (with a username), TLS, VeNCrypt
    VNCCORE_AUTH_WINDOWS = 1,  // UltraVNC MS-Logon II (Windows account)
};

typedef struct {
    const char *host;          // UTF-8
    int port;
    const char *username;      // UTF-8, may be empty
    const char *password;      // UTF-8, may be empty
    /// LibVNCClient's encodings string: names separated by spaces, preferred first.
    const char *encodings;
    /// 8 bits per pixel (BGR233) instead of true colour.
    bool eightBitColor;
    int auth;                  // VNCCORE_AUTH_*
    /// PEM file with the certificates a VeNCrypt X509 server is checked against. NULL =
    /// such servers cannot be verified, and are refused.
    const char *trustAnchorsFile;
} VNCCoreConfig;

/// Writes LibVNCClient's messages to <dir>/mRemoteNXT-VNC.log as well while enabled.
void vnccore_set_diagnostic_logging(bool enabled, const char *dir);

/// Copies everything it needs from cfg. Nothing happens until vnccore_start.
VNCCore *vnccore_create(const VNCCoreConfig *cfg, VNCCoreCallbacks cb, void *ctx);
void vnccore_start(VNCCore *core);
/// The answer to onLogon. Refused, the connection ends (VNC.Reason.NotTrusted) and the server
/// has been sent nothing made from the password. Ignored when nothing was asked, or it has
/// been answered.
void vnccore_answer_logon(VNCCore *core, bool allow);
/// Asks the connection to end; returns at once. onDisconnected follows, from the thread.
void vnccore_stop(VNCCore *core);
/// Only after onDisconnected (or for a core never started).
void vnccore_free(VNCCore *core);

/// Pointer position in desktop pixels and the button mask: 1 left, 2 middle, 4 right,
/// 8/16 wheel up/down, 32/64 wheel left/right.
void vnccore_pointer(VNCCore *core, int x, int y, int buttonMask);
/// An X11 keysym, pressed or released.
void vnccore_key(VNCCore *core, uint32_t keysym, bool down);
/// Puts text on the server's clipboard, in its turn among the keys and the clicks: a Paste
/// sent after it is for this text.
void vnccore_clipboard(VNCCore *core, const char *utf8);

#ifdef __cplusplus
}
#endif

#endif
