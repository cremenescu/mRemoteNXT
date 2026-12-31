/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// A window into the RDP engine for the tests. RDPProbe.c compiles App/RDP/RDPCore.c and
// App/LogPrivacy.c itself (the test target does not list them), so it can reach what the engine
// keeps to itself: the settings it hands FreeRDP, the reason table, and the clipboard handlers.
// Plain C, without FreeRDP's headers, like RDPCore.h: Objective-C and WinPR disagree about IID.
#ifndef RDPPROBE_H
#define RDPPROBE_H

#include "RDPCore.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - Input the engine sends

enum { RDPPROBE_MOUSE = 1, RDPPROBE_KEY = 2, RDPPROBE_UNICODE = 3, RDPPROBE_PAUSE = 4 };

typedef struct {
    int kind;
    uint16_t flags;
    uint16_t x, y;      // mouse
    uint16_t code;      // scancode or UTF-16 unit
} RDPProbeInput;

/// While on, input the engine sends is kept here instead of reaching FreeRDP, which would
/// drop it anyway outside a live session. Off, it goes out as in the app.
void rdpprobe_record_input(bool on);
/// The input recorded since the last call, oldest first. Returns how many, at most `max`.
int rdpprobe_take_input(RDPProbeInput *out, int max);

// MARK: - What the engine told FreeRDP

/// A setting by its FreeRDP name ("FreeRDP_ServerPort"). An unknown name fails the lookup:
/// rdpprobe_has_setting says whether the name exists at all.
bool rdpprobe_has_setting(const char *name);
bool rdpprobe_bool(RDPCore *core, const char *name);
uint32_t rdpprobe_uint32(RDPCore *core, const char *name);
/// NULL when unset. Valid until the setting changes.
const char *rdpprobe_string(RDPCore *core, const char *name);

/// Folders redirected as drives.
int rdpprobe_drive_count(RDPCore *core);
bool rdpprobe_drive(RDPCore *core, int index, char *name, size_t nameSize, char *path, size_t pathSize);
/// The arguments a channel was added with, space-separated ("rdpsnd sys:mrng"). false = no
/// such channel.
bool rdpprobe_static_channel(RDPCore *core, const char *name, char *args, size_t size);
bool rdpprobe_dynamic_channel(RDPCore *core, const char *name, char *args, size_t size);

/// The versions of the graphics pipeline a server is offered (RDPGFX_CAPVERSION_*), in order,
/// read from the message FreeRDP's own graphics channel sends when a session opens it.
/// Returns how many the message has, of which at most `max` go to `out`; -1 when the channel
/// did not open or its first message was something else.
int rdpprobe_graphics_versions(RDPCore *core, uint32_t *out, int max);
/// Whether the FreeRDP the tests run with is this version or a later one.
bool rdpprobe_library_is_at_least(int major, int minor);

/// true when missing credentials would be asked for by FreeRDP's own command-line prompt,
/// which reads the terminal: a GUI app has none.
bool rdpprobe_asks_on_terminal(RDPCore *core);

/// Calls the engine's AuthenticateEx as FreeRDP does when it wants the account, for reason
/// "nla", "rdstls", "gateway", "tls", "rdp" or "smartcard", with this user name and password
/// (NULL = none). Returns the answer: true = go on. *endKey gets the sentence a connection
/// stopped there shows (NULL = FreeRDP's own wording for ERRCONNECT_CONNECT_CANCELLED).
bool rdpprobe_authenticate(RDPCore *core, const char *reason, const char *user,
                           const char *password, const char **endKey);

// MARK: - Reconnecting

/// Shortens the engine's pause between reconnect tries and the time a session that came back
/// has to stay up before its next drop starts the count again, so a test gets through all
/// the tries in moments. rdpprobe_restore_reconnect_timing puts the app's values back.
void rdpprobe_shorten_reconnect_timing(int pauseMs, int settleMs);
void rdpprobe_restore_reconnect_timing(void);

// MARK: - The diagnostic log

/// The size at which the diagnostic log rotates; 0 puts the app's 50 MB back.
void rdpprobe_set_log_limit(long long bytes);
/// One line through FreeRDP's logging (WLog), at INFO, the way the engine's own lines go.
void rdpprobe_log(const char *text);
/// The root logger's level (WLOG_TRACE 0 ... WLOG_OFF 6), so a test can put it back.
uint32_t rdpprobe_log_level(void);
void rdpprobe_set_log_level(uint32_t level);
/// One of the messages the log knows to have a name in them: the printf format, and a letter for
/// each value in it (LogPrivacy.c says which). false past the last one.
bool rdpprobe_log_message(int index, const char **format, const char **values);
/// Both logs, RDP's and VNC's, forget the servers and the numbers they gave: the next name left
/// out is number 1.
void rdpprobe_forget_log_names(void);

// MARK: - Why a session ended

/// FreeRDP's error code for one of its names ("FREERDP_ERROR_LOGOFF_BY_USER"), UINT32_MAX
/// for a name this table does not know.
uint32_t rdpprobe_error_code(const char *name);
/// The engine's own table: the key of the sentence the app shows, NULL when it has none.
const char *rdpprobe_reason_key(uint32_t code);

// MARK: - The clipboard channel, without a server

/// Stands in for FreeRDP's cliprdr channel: the engine is told the channel connected and
/// wires its handlers into it, as in a session. What the engine sends on it is written down
/// one line per message; what the server would send is played in by the calls below.
typedef struct RDPProbeClipboard RDPProbeClipboard;

RDPProbeClipboard *rdpprobe_clipboard_attach(RDPCore *core);
/// The channel closes (the engine is told), then the stand-in is freed.
void rdpprobe_clipboard_detach(RDPProbeClipboard *clip);

/// The messages the engine sent since the last call, as lines:
///   "caps v2 flags 0x00000012"      ClientCapabilities, general set
///   "formats 13 8 49309:FileGroupDescriptorW"   ClientFormatList (just "formats" when empty)
///   "list-response ok"              ClientFormatListResponse
///   "lock 1" / "unlock 1"           Client(Un)LockClipboardData
///   "request 13"                    ClientFormatDataRequest
///   "response ok 12" / "response fail 0"         ClientFormatDataResponse, data length
///   "contents 7 index 2 size pos 0:0 count 8 clip -"   ClientFileContentsRequest
///                                   (size|range, position high:low, clip id or -)
///   "contents-response 7 ok 8"      ClientFileContentsResponse, data length
/// Returned as one malloc'd string, lines separated by '\n'; the caller frees it.
char *rdpprobe_clipboard_take_sent(RDPProbeClipboard *clip);
/// The data of the last ClientFormatDataResponse. Valid until the next one.
const uint8_t *rdpprobe_clipboard_last_response(RDPProbeClipboard *clip, uint32_t *size);
/// The data of the last ClientFileContentsResponse. Valid until the next one.
const uint8_t *rdpprobe_clipboard_last_contents(RDPProbeClipboard *clip, uint32_t *size);
/// ClientLockClipboardData fails from now on (the server refused the lock).
void rdpprobe_clipboard_refuse_locks(RDPProbeClipboard *clip, bool refuse);
/// The id the next lock would take is this one plus one, as after a long session.
void rdpprobe_clipboard_set_last_lock_id(RDPProbeClipboard *clip, uint32_t id);
/// The id under which this Mac registered "FileGroupDescriptorW", 0 if it could not.
uint32_t rdpprobe_clipboard_file_format_id(RDPProbeClipboard *clip);

// The server's side.
void rdpprobe_clipboard_server_caps(RDPProbeClipboard *clip, uint32_t generalFlags);
void rdpprobe_clipboard_monitor_ready(RDPProbeClipboard *clip);
/// A format list: ids, with a name where the format has one (NULL entries for the rest).
void rdpprobe_clipboard_server_formats(RDPProbeClipboard *clip, const uint32_t *ids,
                                       const char *const *names, int count);
/// The answer to the engine's last data request.
void rdpprobe_clipboard_server_data(RDPProbeClipboard *clip, bool ok, const void *data, uint32_t size);
/// The server pastes: it asks for this format of the Mac's clipboard.
void rdpprobe_clipboard_server_wants(RDPProbeClipboard *clip, uint32_t formatId);
/// The answer to a file contents request.
void rdpprobe_clipboard_server_contents(RDPProbeClipboard *clip, uint32_t streamId, bool ok,
                                        const void *data, uint32_t size);
/// The server reads a file the Mac offered: its size, or `length` bytes from `offset`.
void rdpprobe_clipboard_server_reads(RDPProbeClipboard *clip, uint32_t streamId, uint32_t listIndex,
                                     bool sizeOnly, uint64_t offset, uint32_t length);

// MARK: - The display control channel, without a server

typedef struct RDPProbeDisplay RDPProbeDisplay;

/// The engine is told the channel connected; the layouts it sends are written down.
RDPProbeDisplay *rdpprobe_display_attach(RDPCore *core);
void rdpprobe_display_detach(RDPProbeDisplay *disp);
/// Layouts sent since the last call, one line each, "1000x700 scale 180/180 primary";
/// malloc'd, the caller frees it.
char *rdpprobe_display_take_sent(RDPProbeDisplay *disp);

// MARK: - File lists (MS-RDPECLIP CLIPRDR_FILELIST)

typedef struct {
    char name[520];       // UTF-8, backslash-separated, relative to what was copied
    bool directory;
    bool hasSize;
    uint64_t size;
} RDPProbeFile;

/// A file list as a Windows server sends it, every descriptor carrying attributes, size and
/// write time. malloc'd; the caller frees it.
uint8_t *rdpprobe_file_list(const RDPProbeFile *files, int count, uint32_t *size);
/// Reads one back. Returns how many entries (at most `max`), -1 when it does not parse.
int rdpprobe_parse_file_list(const uint8_t *data, uint32_t size, RDPProbeFile *out, int max);

#ifdef __cplusplus
}
#endif

#endif
