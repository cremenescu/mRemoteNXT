/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// The RDP engine, compiled here for the tests (see RDPProbe.h). The only change to it is in
// where its input goes: the four FreeRDP calls that send keys and the mouse are renamed
// below before RDPCore.c is read, so they land in this file first. Everything else is the
// engine's own code, exactly as the app runs it.

// CoreFoundation before WinPR, in the order RDPCore.c keeps (see the note there).
#include <CoreFoundation/CoreFoundation.h>

#include <freerdp/freerdp.h>
#include <freerdp/input.h>

static BOOL probe_send_mouse(rdpInput *input, UINT16 flags, UINT16 x, UINT16 y);
static BOOL probe_send_keyboard(rdpInput *input, UINT16 flags, UINT8 code);
static BOOL probe_send_unicode(rdpInput *input, UINT16 flags, UINT16 code);
static BOOL probe_send_pause(rdpInput *input);

#define freerdp_input_send_mouse_event probe_send_mouse
#define freerdp_input_send_keyboard_event probe_send_keyboard
#define freerdp_input_send_unicode_keyboard_event probe_send_unicode
#define freerdp_input_send_keyboard_pause_event probe_send_pause
#include "RDPCore.c"
#undef freerdp_input_send_mouse_event
#undef freerdp_input_send_keyboard_event
#undef freerdp_input_send_unicode_keyboard_event
#undef freerdp_input_send_keyboard_pause_event
#include "LogPrivacy.c"

#include "RDPProbe.h"

#include <freerdp/addin.h>
#include <freerdp/client.h>
#include <freerdp/client/channels.h>
#include <freerdp/dvc.h>
#include <freerdp/error.h>
#include <winpr/cast.h>
#include <winpr/stream.h>
#include <winpr/string.h>

#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>

// MARK: - Input

static pthread_mutex_t inputLock = PTHREAD_MUTEX_INITIALIZER;
static bool inputRecording;
static RDPProbeInput inputs[1024];
static int inputCount;

/// true = kept here, so it does not go out.
static bool keep_input(RDPProbeInput e) {
    pthread_mutex_lock(&inputLock);
    const bool on = inputRecording;
    if (on && inputCount < (int)ARRAYSIZE(inputs)) inputs[inputCount++] = e;
    pthread_mutex_unlock(&inputLock);
    return on;
}

static BOOL probe_send_mouse(rdpInput *input, UINT16 flags, UINT16 x, UINT16 y) {
    if (keep_input((RDPProbeInput){ .kind = RDPPROBE_MOUSE, .flags = flags, .x = x, .y = y })) return TRUE;
    return freerdp_input_send_mouse_event(input, flags, x, y);
}

static BOOL probe_send_keyboard(rdpInput *input, UINT16 flags, UINT8 code) {
    if (keep_input((RDPProbeInput){ .kind = RDPPROBE_KEY, .flags = flags, .code = code })) return TRUE;
    return freerdp_input_send_keyboard_event(input, flags, code);
}

static BOOL probe_send_unicode(rdpInput *input, UINT16 flags, UINT16 code) {
    if (keep_input((RDPProbeInput){ .kind = RDPPROBE_UNICODE, .flags = flags, .code = code })) return TRUE;
    return freerdp_input_send_unicode_keyboard_event(input, flags, code);
}

static BOOL probe_send_pause(rdpInput *input) {
    if (keep_input((RDPProbeInput){ .kind = RDPPROBE_PAUSE })) return TRUE;
    return freerdp_input_send_keyboard_pause_event(input);
}

void rdpprobe_record_input(bool on) {
    pthread_mutex_lock(&inputLock);
    inputRecording = on;
    inputCount = 0;
    pthread_mutex_unlock(&inputLock);
}

int rdpprobe_take_input(RDPProbeInput *out, int max) {
    pthread_mutex_lock(&inputLock);
    const int n = inputCount < max ? inputCount : max;
    memcpy(out, inputs, (size_t)n * sizeof(*out));
    inputCount = 0;
    pthread_mutex_unlock(&inputLock);
    return n;
}

// MARK: - Settings

static SSIZE_T key_of(const char *name, SSIZE_T type) {
    if (!name) return -1;
    const SSIZE_T key = freerdp_settings_get_key_for_name(name);
    if (key < 0 || (type >= 0 && freerdp_settings_get_type_for_key(key) != type)) return -1;
    return key;
}

bool rdpprobe_has_setting(const char *name) { return key_of(name, -1) >= 0; }

bool rdpprobe_bool(RDPCore *core, const char *name) {
    const SSIZE_T key = key_of(name, RDP_SETTINGS_TYPE_BOOL);
    if (key < 0) return false;
    return freerdp_settings_get_bool(core->context->settings, (FreeRDP_Settings_Keys_Bool)key);
}

uint32_t rdpprobe_uint32(RDPCore *core, const char *name) {
    SSIZE_T key = key_of(name, RDP_SETTINGS_TYPE_UINT32);
    if (key >= 0) return freerdp_settings_get_uint32(core->context->settings, (FreeRDP_Settings_Keys_UInt32)key);
    key = key_of(name, RDP_SETTINGS_TYPE_UINT16);
    if (key >= 0) return freerdp_settings_get_uint16(core->context->settings, (FreeRDP_Settings_Keys_UInt16)key);
    return UINT32_MAX;
}

const char *rdpprobe_string(RDPCore *core, const char *name) {
    const SSIZE_T key = key_of(name, RDP_SETTINGS_TYPE_STRING);
    if (key < 0) return NULL;
    return freerdp_settings_get_string(core->context->settings, (FreeRDP_Settings_Keys_String)key);
}

static const RDPDR_DRIVE *drive_at(RDPCore *core, int index) {
    rdpSettings *s = core->context->settings;
    const UINT32 n = freerdp_settings_get_uint32(s, FreeRDP_DeviceCount);
    int seen = 0;
    for (UINT32 i = 0; i < n; i++) {
        const RDPDR_DEVICE *d = freerdp_settings_get_pointer_array(s, FreeRDP_DeviceArray, i);
        if (!d || d->Type != RDPDR_DTYP_FILESYSTEM) continue;
        if (seen++ == index) return (const RDPDR_DRIVE *)d;
    }
    return NULL;
}

int rdpprobe_drive_count(RDPCore *core) {
    int n = 0;
    while (drive_at(core, n)) n++;
    return n;
}

bool rdpprobe_drive(RDPCore *core, int index, char *name, size_t nameSize, char *path, size_t pathSize) {
    const RDPDR_DRIVE *d = drive_at(core, index);
    if (!d) return false;
    snprintf(name, nameSize, "%s", d->device.Name ? d->device.Name : "");
    snprintf(path, pathSize, "%s", d->Path ? d->Path : "");
    return true;
}

static bool join_args(const ADDIN_ARGV *argv, char *args, size_t size) {
    if (!argv || size == 0) return false;
    args[0] = '\0';
    for (int i = 0; i < argv->argc; i++) {
        if (i) strlcat(args, " ", size);
        strlcat(args, argv->argv[i], size);
    }
    return true;
}

bool rdpprobe_static_channel(RDPCore *core, const char *name, char *args, size_t size) {
    return join_args(freerdp_static_channel_collection_find(core->context->settings, name), args, size);
}

bool rdpprobe_dynamic_channel(RDPCore *core, const char *name, char *args, size_t size) {
    return join_args(freerdp_dynamic_channel_collection_find(core->context->settings, name), args, size);
}

// What FreeRDP's graphics plugin finds around it when a session opens its channel: a place
// to register, a listener to answer, and a channel to write to. What it writes first is kept.
typedef struct {
    IDRDYNVC_ENTRY_POINTS entry;
    IWTSVirtualChannelManager manager;
    IWTSListener listener;
    IWTSVirtualChannel channel;
    rdpContext *context;
    IWTSPlugin *plugin;
    IWTSListenerCallback *onConnection;
    BYTE message[1024];
    size_t messageSize;
} GraphicsChannel;

#define GRAPHICS_CHANNEL(pointer, member) \
    ((GraphicsChannel *)(void *)((char *)(pointer) - offsetof(GraphicsChannel, member)))

static UINT gfx_register(IDRDYNVC_ENTRY_POINTS *e, const char *name, IWTSPlugin *plugin) {
    (void)name;
    GRAPHICS_CHANNEL(e, entry)->plugin = plugin;
    return CHANNEL_RC_OK;
}

static IWTSPlugin *gfx_registered(IDRDYNVC_ENTRY_POINTS *e, const char *name) {
    (void)name;
    return GRAPHICS_CHANNEL(e, entry)->plugin;
}

static rdpContext *gfx_context(IDRDYNVC_ENTRY_POINTS *e) {
    return GRAPHICS_CHANNEL(e, entry)->context;
}

static rdpSettings *gfx_settings(IDRDYNVC_ENTRY_POINTS *e) { return gfx_context(e)->settings; }

static UINT gfx_listen(IWTSVirtualChannelManager *m, const char *name, ULONG flags,
                       IWTSListenerCallback *callback, IWTSListener **listener) {
    (void)name; (void)flags;
    GraphicsChannel *g = GRAPHICS_CHANNEL(m, manager);
    g->onConnection = callback;
    *listener = &g->listener;
    return CHANNEL_RC_OK;
}

static UINT gfx_write(IWTSVirtualChannel *c, ULONG size, const BYTE *data, void *reserved) {
    (void)reserved;
    GraphicsChannel *g = GRAPHICS_CHANNEL(c, channel);
    if (g->messageSize == 0 && size <= sizeof(g->message)) {
        memcpy(g->message, data, size);
        g->messageSize = size;
    }
    return CHANNEL_RC_OK;
}

static UINT gfx_close(IWTSVirtualChannel *c) { (void)c; return CHANNEL_RC_OK; }

// RDPGFX_CAPS_ADVERTISE_PDU (MS-RDPEGFX 2.2.2.18): the header, how many sets, then each one
// as a version, the length of its data, and the data.
static int graphics_versions_in(const BYTE *message, size_t size, uint32_t *out, int max) {
    wStream buffer;
    wStream *s = Stream_StaticConstInit(&buffer, message, size);
    if (!s || Stream_GetRemainingLength(s) < RDPGFX_HEADER_SIZE + 2) return -1;
    UINT16 command = 0, count = 0;
    Stream_Read_UINT16(s, command);
    Stream_Seek(s, RDPGFX_HEADER_SIZE - 2);
    Stream_Read_UINT16(s, count);
    if (command != RDPGFX_CMDID_CAPSADVERTISE) return -1;
    for (int i = 0; i < count; i++) {
        if (Stream_GetRemainingLength(s) < 8) return -1;
        UINT32 version = 0, length = 0;
        Stream_Read_UINT32(s, version);
        Stream_Read_UINT32(s, length);
        if (Stream_GetRemainingLength(s) < length) return -1;
        Stream_Seek(s, length);
        if (i < max) out[i] = version;
    }
    return count;
}

int rdpprobe_graphics_versions(RDPCore *core, uint32_t *out, int max) {
    GraphicsChannel g = {
        .entry = { .RegisterPlugin = gfx_register, .GetPlugin = gfx_registered,
                   .GetRdpSettings = gfx_settings, .GetRdpContext = gfx_context },
        .manager = { .CreateListener = gfx_listen },
        .channel = { .Write = gfx_write, .Close = gfx_close },
        .context = core->context,
    };
    PVIRTUALCHANNELENTRY found = freerdp_channels_load_static_addin_entry(
        RDPGFX_CHANNEL_NAME, NULL, NULL, FREERDP_ADDIN_CHANNEL_DYNAMIC);
    if (!found) return -1;
    PDVC_PLUGIN_ENTRY load = WINPR_FUNC_PTR_CAST(found, PDVC_PLUGIN_ENTRY);
    if (load(&g.entry) != CHANNEL_RC_OK || !g.plugin) return -1;

    int count = -1;
    BOOL accept = TRUE;
    IWTSVirtualChannelCallback *session = NULL;
    if (g.plugin->Initialize(g.plugin, &g.manager) == CHANNEL_RC_OK && g.onConnection &&
        g.onConnection->OnNewChannelConnection(g.onConnection, &g.channel, NULL, &accept,
                                               &session) == CHANNEL_RC_OK && session) {
        if (session->OnOpen(session) == CHANNEL_RC_OK) {
            count = graphics_versions_in(g.message, g.messageSize, out, max);
        }
        if (session->OnClose(session) != CHANNEL_RC_OK) count = -1;
    }
    if (g.plugin->Terminated(g.plugin) != CHANNEL_RC_OK) count = -1;
    return count;
}

bool rdpprobe_library_is_at_least(int major, int minor) {
    int libraryMajor = 0, libraryMinor = 0;
    freerdp_get_version(&libraryMajor, &libraryMinor, NULL);
    return libraryMajor > major || (libraryMajor == major && libraryMinor >= minor);
}

bool rdpprobe_asks_on_terminal(RDPCore *core) {
    return core->context->instance->AuthenticateEx == client_cli_authenticate_ex;
}

bool rdpprobe_authenticate(RDPCore *core, const char *reason, const char *user,
                           const char *password, const char **endKey) {
    static const struct { const char *name; rdp_auth_reason reason; } reasons[] = {
        { "nla", AUTH_NLA }, { "rdstls", AUTH_RDSTLS }, { "gateway", GW_AUTH_RDG },
        { "tls", AUTH_TLS }, { "rdp", AUTH_RDP }, { "smartcard", AUTH_SMARTCARD_PIN },
    };
    int found = -1;
    for (size_t i = 0; i < sizeof(reasons) / sizeof(reasons[0]); i++)
        if (strcmp(reasons[i].name, reason) == 0) found = (int)i;
    if (found < 0) return false;
    // FreeRDP hands the callback its own allocated copies and frees what comes back.
    char *u = user ? strdup(user) : NULL, *p = password ? strdup(password) : NULL, *d = NULL;
    core->missingAccount = MRNG_HAS_ACCOUNT;
    freerdp *instance = core->context->instance;
    const BOOL answer = instance->AuthenticateEx(instance, &u, &p, &d, reasons[found].reason);
    free(u);
    free(p);
    free(d);
    if (endKey) *endKey = mrng_end_key(core, FREERDP_ERROR_CONNECT_CANCELLED);
    return answer;
}

// MARK: - Reconnecting

static int appReconnectPauseMs = -1;   // the app's values, kept at the first change
static ULONGLONG appReconnectSettleMs;

void rdpprobe_shorten_reconnect_timing(int pauseMs, int settleMs) {
    if (appReconnectPauseMs < 0) {
        appReconnectPauseMs = reconnectPauseMs;
        appReconnectSettleMs = reconnectSettleMs;
    }
    reconnectPauseMs = pauseMs;
    reconnectSettleMs = (ULONGLONG)settleMs;
}

void rdpprobe_restore_reconnect_timing(void) {
    if (appReconnectPauseMs < 0) return;
    reconnectPauseMs = appReconnectPauseMs;
    reconnectSettleMs = appReconnectSettleMs;
}

// MARK: - The diagnostic log

void rdpprobe_set_log_limit(long long bytes) {
    pthread_mutex_lock(&diagLogLock);
    diagLogMaxBytes = bytes > 0 ? bytes : DIAG_LOG_MAX_BYTES;
    pthread_mutex_unlock(&diagLogLock);
}

void rdpprobe_log(const char *text) {
    WLog_Print(WLog_Get("com.mremotenxt.tests"), WLOG_INFO, "%s", text);
}

uint32_t rdpprobe_log_level(void) {
    return WLog_GetLogLevel(WLog_GetRoot());
}

void rdpprobe_set_log_level(uint32_t level) {
    WLog_SetLogLevel(WLog_GetRoot(), level);
}

bool rdpprobe_log_message(int index, const char **format, const char **values) {
    if (index < 0 || (size_t)index >= ARRAYSIZE(logMessages)) return false;
    *format = logMessages[index].format;
    *values = logMessages[index].values;
    return true;
}

void rdpprobe_forget_log_names(void) {
    pthread_mutex_lock(&logPrivacyLock);
    for (int kind = 0; kind < LOG_KINDS; kind++) {
        while (logNames[kind].count > 0) free(logNames[kind].names[--logNames[kind].count].text);
        logNames[kind].numbered = 0;
    }
    pthread_mutex_unlock(&logPrivacyLock);
}

// MARK: - Reasons

#define ERROR_NAME(e) { #e, e }
static const struct { const char *name; UINT32 code; } errorNames[] = {
    ERROR_NAME(FREERDP_ERROR_SUCCESS),
    ERROR_NAME(FREERDP_ERROR_RPC_INITIATED_DISCONNECT),
    ERROR_NAME(FREERDP_ERROR_RPC_INITIATED_LOGOFF),
    ERROR_NAME(FREERDP_ERROR_IDLE_TIMEOUT),
    ERROR_NAME(FREERDP_ERROR_LOGON_TIMEOUT),
    ERROR_NAME(FREERDP_ERROR_DISCONNECTED_BY_OTHER_CONNECTION),
    ERROR_NAME(FREERDP_ERROR_SERVER_DENIED_CONNECTION),
    ERROR_NAME(FREERDP_ERROR_SERVER_INSUFFICIENT_PRIVILEGES),
    ERROR_NAME(FREERDP_ERROR_SERVER_FRESH_CREDENTIALS_REQUIRED),
    ERROR_NAME(FREERDP_ERROR_RPC_INITIATED_DISCONNECT_BY_USER),
    ERROR_NAME(FREERDP_ERROR_LOGOFF_BY_USER),
    ERROR_NAME(FREERDP_ERROR_AUTHENTICATION_FAILED),
    ERROR_NAME(FREERDP_ERROR_CONNECT_LOGON_FAILURE),
    ERROR_NAME(FREERDP_ERROR_CONNECT_WRONG_PASSWORD),
    ERROR_NAME(FREERDP_ERROR_CONNECT_PASSWORD_EXPIRED),
    ERROR_NAME(FREERDP_ERROR_CONNECT_PASSWORD_MUST_CHANGE),
    ERROR_NAME(FREERDP_ERROR_CONNECT_ACCOUNT_DISABLED),
    ERROR_NAME(FREERDP_ERROR_CONNECT_ACCOUNT_RESTRICTION),
    ERROR_NAME(FREERDP_ERROR_CONNECT_ACCOUNT_LOCKED_OUT),
    ERROR_NAME(FREERDP_ERROR_DNS_NAME_NOT_FOUND),
    ERROR_NAME(FREERDP_ERROR_CONNECT_FAILED),
    ERROR_NAME(FREERDP_ERROR_CONNECT_TRANSPORT_FAILED),
    ERROR_NAME(FREERDP_ERROR_TLS_CONNECT_FAILED),
    ERROR_NAME(FREERDP_ERROR_CONNECT_CANCELLED),
    ERROR_NAME(FREERDP_ERROR_PRE_CONNECT_FAILED),
    ERROR_NAME(FREERDP_ERROR_SECURITY_NEGO_CONNECT_FAILED),
};

uint32_t rdpprobe_error_code(const char *name) {
    for (size_t i = 0; i < ARRAYSIZE(errorNames); i++)
        if (name && strcmp(errorNames[i].name, name) == 0) return errorNames[i].code;
    return UINT32_MAX;
}

const char *rdpprobe_reason_key(uint32_t code) { return mrng_reason_key(code); }

// MARK: - Clipboard

struct RDPProbeClipboard {
    CliprdrClientContext context;   // first, so the engine's pointer leads back here
    RDPCore *core;
    char *sent;
    size_t sentLength;
    uint8_t *response;
    uint32_t responseSize;
    uint8_t *contents;
    uint32_t contentsSize;
    bool refuseLocks;
};

static RDPProbeClipboard *clip_of(CliprdrClientContext *c) { return (RDPProbeClipboard *)c; }

__attribute__((format(printf, 2, 3)))
static void clip_say(RDPProbeClipboard *clip, const char *format, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, format);
    vsnprintf(line, sizeof(line), format, ap);
    va_end(ap);
    const size_t n = strlen(line);
    char *grown = realloc(clip->sent, clip->sentLength + n + 2);
    if (!grown) return;
    clip->sent = grown;
    memcpy(clip->sent + clip->sentLength, line, n);
    clip->sentLength += n;
    clip->sent[clip->sentLength++] = '\n';
    clip->sent[clip->sentLength] = '\0';
}

static void keep_bytes(uint8_t **buffer, uint32_t *size, const BYTE *data, UINT32 length) {
    free(*buffer);
    *buffer = NULL;
    *size = 0;
    if (!data || !length) return;
    *buffer = malloc(length);
    if (!*buffer) return;
    memcpy(*buffer, data, length);
    *size = length;
}

static UINT clip_capabilities(CliprdrClientContext *c, const CLIPRDR_CAPABILITIES *caps) {
    const BYTE *p = (const BYTE *)caps->capabilitySets;
    for (UINT32 i = 0; i < caps->cCapabilitiesSets; i++) {
        const CLIPRDR_CAPABILITY_SET *set = (const CLIPRDR_CAPABILITY_SET *)p;
        if (set->capabilitySetType == CB_CAPSTYPE_GENERAL) {
            const CLIPRDR_GENERAL_CAPABILITY_SET *g = (const CLIPRDR_GENERAL_CAPABILITY_SET *)set;
            clip_say(clip_of(c), "caps v%u flags 0x%08X", g->version, g->generalFlags);
        } else {
            clip_say(clip_of(c), "caps type %u", set->capabilitySetType);
        }
        if (set->capabilitySetLength == 0) break;
        p += set->capabilitySetLength;
    }
    return CHANNEL_RC_OK;
}

static UINT clip_format_list(CliprdrClientContext *c, const CLIPRDR_FORMAT_LIST *list) {
    char line[1024] = "formats";
    size_t used = strlen(line);
    for (UINT32 i = 0; i < list->numFormats && used < sizeof(line) - 1; i++) {
        const CLIPRDR_FORMAT *f = &list->formats[i];
        used += (size_t)snprintf(line + used, sizeof(line) - used, (f->formatName && f->formatName[0]) ? " %u:%s" : " %u",
                                 f->formatId, f->formatName);
    }
    clip_say(clip_of(c), "%s", line);
    return CHANNEL_RC_OK;
}

static UINT clip_list_response(CliprdrClientContext *c, const CLIPRDR_FORMAT_LIST_RESPONSE *r) {
    clip_say(clip_of(c), "list-response %s", (r->common.msgFlags & CB_RESPONSE_OK) ? "ok" : "fail");
    return CHANNEL_RC_OK;
}

static UINT clip_lock(CliprdrClientContext *c, const CLIPRDR_LOCK_CLIPBOARD_DATA *lock) {
    clip_say(clip_of(c), "lock %u", lock->clipDataId);
    return clip_of(c)->refuseLocks ? ERROR_INTERNAL_ERROR : CHANNEL_RC_OK;
}

static UINT clip_unlock(CliprdrClientContext *c, const CLIPRDR_UNLOCK_CLIPBOARD_DATA *unlock) {
    clip_say(clip_of(c), "unlock %u", unlock->clipDataId);
    return CHANNEL_RC_OK;
}

static UINT clip_data_request(CliprdrClientContext *c, const CLIPRDR_FORMAT_DATA_REQUEST *r) {
    clip_say(clip_of(c), "request %u", r->requestedFormatId);
    return CHANNEL_RC_OK;
}

static UINT clip_data_response(CliprdrClientContext *c, const CLIPRDR_FORMAT_DATA_RESPONSE *r) {
    RDPProbeClipboard *clip = clip_of(c);
    const bool ok = (r->common.msgFlags & CB_RESPONSE_OK) != 0;
    keep_bytes(&clip->response, &clip->responseSize, r->requestedFormatData, ok ? r->common.dataLen : 0);
    clip_say(clip, "response %s %u", ok ? "ok" : "fail", r->common.dataLen);
    return CHANNEL_RC_OK;
}

static UINT clip_contents_request(CliprdrClientContext *c, const CLIPRDR_FILE_CONTENTS_REQUEST *r) {
    char id[16] = "-";
    if (r->haveClipDataId) snprintf(id, sizeof(id), "%u", r->clipDataId);
    clip_say(clip_of(c), "contents %u index %u %s pos %u:%u count %u clip %s", r->streamId, r->listIndex,
             (r->dwFlags & FILECONTENTS_SIZE) ? "size" : "range", r->nPositionHigh, r->nPositionLow,
             r->cbRequested, id);
    return CHANNEL_RC_OK;
}

static UINT clip_contents_response(CliprdrClientContext *c, const CLIPRDR_FILE_CONTENTS_RESPONSE *r) {
    RDPProbeClipboard *clip = clip_of(c);
    const bool ok = (r->common.msgFlags & CB_RESPONSE_OK) != 0;
    keep_bytes(&clip->contents, &clip->contentsSize, r->requestedData, ok ? r->cbRequested : 0);
    clip_say(clip, "contents-response %u %s %u", r->streamId, ok ? "ok" : "fail", ok ? r->cbRequested : 0);
    return CHANNEL_RC_OK;
}

RDPProbeClipboard *rdpprobe_clipboard_attach(RDPCore *core) {
    RDPProbeClipboard *clip = calloc(1, sizeof(*clip));
    if (!clip) return NULL;
    clip->core = core;
    CliprdrClientContext *c = &clip->context;
    c->rdpcontext = core->context;
    c->ClientCapabilities = clip_capabilities;
    c->ClientFormatList = clip_format_list;
    c->ClientFormatListResponse = clip_list_response;
    c->ClientLockClipboardData = clip_lock;
    c->ClientUnlockClipboardData = clip_unlock;
    c->ClientFormatDataRequest = clip_data_request;
    c->ClientFormatDataResponse = clip_data_response;
    c->ClientFileContentsRequest = clip_contents_request;
    c->ClientFileContentsResponse = clip_contents_response;

    ChannelConnectedEventArgs e;
    memset(&e, 0, sizeof(e));
    e.name = CLIPRDR_SVC_CHANNEL_NAME;
    e.pInterface = c;
    on_channel_connected(core->context, &e);
    return clip;
}

void rdpprobe_clipboard_detach(RDPProbeClipboard *clip) {
    if (!clip) return;
    ChannelDisconnectedEventArgs e;
    memset(&e, 0, sizeof(e));
    e.name = CLIPRDR_SVC_CHANNEL_NAME;
    e.pInterface = &clip->context;
    on_channel_disconnected(clip->core->context, &e);
    free(clip->sent);
    free(clip->response);
    free(clip->contents);
    free(clip);
}

char *rdpprobe_clipboard_take_sent(RDPProbeClipboard *clip) {
    char *sent = clip->sent ? clip->sent : strdup("");
    if (sent && sent[0] && sent[strlen(sent) - 1] == '\n') sent[strlen(sent) - 1] = '\0';
    clip->sent = NULL;
    clip->sentLength = 0;
    return sent;
}

const uint8_t *rdpprobe_clipboard_last_response(RDPProbeClipboard *clip, uint32_t *size) {
    *size = clip->responseSize;
    return clip->response;
}

const uint8_t *rdpprobe_clipboard_last_contents(RDPProbeClipboard *clip, uint32_t *size) {
    *size = clip->contentsSize;
    return clip->contents;
}

void rdpprobe_clipboard_refuse_locks(RDPProbeClipboard *clip, bool refuse) { clip->refuseLocks = refuse; }

void rdpprobe_clipboard_set_last_lock_id(RDPProbeClipboard *clip, uint32_t id) { clip->core->nextClipDataId = id; }

uint32_t rdpprobe_clipboard_file_format_id(RDPProbeClipboard *clip) { return clip->core->fileFormatId; }

void rdpprobe_clipboard_server_caps(RDPProbeClipboard *clip, uint32_t generalFlags) {
    CLIPRDR_GENERAL_CAPABILITY_SET general = {0};
    general.capabilitySetType = CB_CAPSTYPE_GENERAL;
    general.capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN;
    general.version = CB_CAPS_VERSION_2;
    general.generalFlags = generalFlags;
    CLIPRDR_CAPABILITIES caps = {0};
    caps.cCapabilitiesSets = 1;
    caps.capabilitySets = (CLIPRDR_CAPABILITY_SET *)&general;
    (void)clip->context.ServerCapabilities(&clip->context, &caps);
}

void rdpprobe_clipboard_monitor_ready(RDPProbeClipboard *clip) {
    CLIPRDR_MONITOR_READY ready = {0};
    (void)clip->context.MonitorReady(&clip->context, &ready);
}

void rdpprobe_clipboard_server_formats(RDPProbeClipboard *clip, const uint32_t *ids,
                                       const char *const *names, int count) {
    CLIPRDR_FORMAT formats[32];
    memset(formats, 0, sizeof(formats));
    if (count > (int)ARRAYSIZE(formats)) count = (int)ARRAYSIZE(formats);
    for (int i = 0; i < count; i++) {
        formats[i].formatId = ids[i];
        formats[i].formatName = (names && names[i]) ? (char *)names[i] : NULL;
    }
    CLIPRDR_FORMAT_LIST list = {0};
    list.numFormats = (UINT32)count;
    list.formats = count ? formats : NULL;
    (void)clip->context.ServerFormatList(&clip->context, &list);
}

void rdpprobe_clipboard_server_data(RDPProbeClipboard *clip, bool ok, const void *data, uint32_t size) {
    CLIPRDR_FORMAT_DATA_RESPONSE response = {0};
    response.common.msgFlags = ok ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
    response.common.dataLen = ok ? size : 0;
    response.requestedFormatData = ok ? data : NULL;
    (void)clip->context.ServerFormatDataResponse(&clip->context, &response);
}

void rdpprobe_clipboard_server_wants(RDPProbeClipboard *clip, uint32_t formatId) {
    CLIPRDR_FORMAT_DATA_REQUEST request = {0};
    request.requestedFormatId = formatId;
    (void)clip->context.ServerFormatDataRequest(&clip->context, &request);
}

void rdpprobe_clipboard_server_contents(RDPProbeClipboard *clip, uint32_t streamId, bool ok,
                                        const void *data, uint32_t size) {
    CLIPRDR_FILE_CONTENTS_RESPONSE response = {0};
    response.common.msgFlags = ok ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
    response.common.dataLen = 4 + (ok ? size : 0);
    response.streamId = streamId;
    response.cbRequested = ok ? size : 0;
    response.requestedData = ok ? data : NULL;
    (void)clip->context.ServerFileContentsResponse(&clip->context, &response);
}

void rdpprobe_clipboard_server_reads(RDPProbeClipboard *clip, uint32_t streamId, uint32_t listIndex,
                                     bool sizeOnly, uint64_t offset, uint32_t length) {
    CLIPRDR_FILE_CONTENTS_REQUEST request = {0};
    request.streamId = streamId;
    request.listIndex = listIndex;
    request.dwFlags = sizeOnly ? FILECONTENTS_SIZE : FILECONTENTS_RANGE;
    request.nPositionLow = sizeOnly ? 0 : (UINT32)(offset & 0xFFFFFFFFu);
    request.nPositionHigh = sizeOnly ? 0 : (UINT32)(offset >> 32);
    request.cbRequested = sizeOnly ? 8 : length;
    (void)clip->context.ServerFileContentsRequest(&clip->context, &request);
}

// MARK: - Display control

struct RDPProbeDisplay {
    DispClientContext context;   // first, as for the clipboard
    RDPCore *core;
    char *sent;
    size_t sentLength;
};

static UINT disp_send_layout(DispClientContext *c, UINT32 count, DISPLAY_CONTROL_MONITOR_LAYOUT *monitors) {
    RDPProbeDisplay *disp = (RDPProbeDisplay *)c;
    for (UINT32 i = 0; i < count; i++) {
        const DISPLAY_CONTROL_MONITOR_LAYOUT *m = &monitors[i];
        char line[160];
        snprintf(line, sizeof(line), "%ux%u scale %u/%u%s", m->Width, m->Height, m->DesktopScaleFactor,
                 m->DeviceScaleFactor, (m->Flags & DISPLAY_CONTROL_MONITOR_PRIMARY) ? " primary" : "");
        const size_t n = strlen(line);
        char *grown = realloc(disp->sent, disp->sentLength + n + 2);
        if (!grown) return ERROR_OUTOFMEMORY;
        disp->sent = grown;
        memcpy(disp->sent + disp->sentLength, line, n);
        disp->sentLength += n;
        disp->sent[disp->sentLength++] = '\n';
        disp->sent[disp->sentLength] = '\0';
    }
    return CHANNEL_RC_OK;
}

RDPProbeDisplay *rdpprobe_display_attach(RDPCore *core) {
    RDPProbeDisplay *disp = calloc(1, sizeof(*disp));
    if (!disp) return NULL;
    disp->core = core;
    disp->context.SendMonitorLayout = disp_send_layout;
    ChannelConnectedEventArgs e;
    memset(&e, 0, sizeof(e));
    e.name = DISP_DVC_CHANNEL_NAME;
    e.pInterface = &disp->context;
    on_channel_connected(core->context, &e);
    return disp;
}

void rdpprobe_display_detach(RDPProbeDisplay *disp) {
    if (!disp) return;
    ChannelDisconnectedEventArgs e;
    memset(&e, 0, sizeof(e));
    e.name = DISP_DVC_CHANNEL_NAME;
    e.pInterface = &disp->context;
    on_channel_disconnected(disp->core->context, &e);
    free(disp->sent);
    free(disp);
}

char *rdpprobe_display_take_sent(RDPProbeDisplay *disp) {
    char *sent = disp->sent ? disp->sent : strdup("");
    if (sent && sent[0] && sent[strlen(sent) - 1] == '\n') sent[strlen(sent) - 1] = '\0';
    disp->sent = NULL;
    disp->sentLength = 0;
    return sent;
}

// MARK: - File lists

uint8_t *rdpprobe_file_list(const RDPProbeFile *files, int count, uint32_t *size) {
    *size = 0;
    if (count <= 0) return NULL;
    FILEDESCRIPTORW *descs = calloc((size_t)count, sizeof(*descs));
    if (!descs) return NULL;
    for (int i = 0; i < count; i++) {
        FILEDESCRIPTORW *d = &descs[i];
        d->dwFlags = FD_ATTRIBUTES | FD_WRITESTIME | FD_SHOWPROGRESSUI;
        if (files[i].hasSize) d->dwFlags |= FD_FILESIZE;
        d->dwFileAttributes = files[i].directory ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL;
        d->nFileSizeHigh = (DWORD)(files[i].size >> 32);
        d->nFileSizeLow = (DWORD)(files[i].size & 0xFFFFFFFFu);
        // 2026-01-01 00:00 UTC as a FILETIME.
        const uint64_t t = 134116992000000000ULL;
        d->ftLastWriteTime.dwHighDateTime = (DWORD)(t >> 32);
        d->ftLastWriteTime.dwLowDateTime = (DWORD)(t & 0xFFFFFFFFu);
        if (ConvertUtf8ToWChar(files[i].name, d->cFileName, ARRAYSIZE(d->cFileName)) < 0) {
            free(descs);
            return NULL;
        }
    }
    BYTE *out = NULL;
    UINT32 outSize = 0;
    const UINT rc = cliprdr_serialize_file_list_ex(CB_STREAM_FILECLIP_ENABLED | CB_HUGE_FILE_SUPPORT_ENABLED,
                                                   descs, (UINT32)count, &out, &outSize);
    free(descs);
    if (rc != CHANNEL_RC_OK) {
        free(out);
        return NULL;
    }
    *size = outSize;
    return out;
}

int rdpprobe_parse_file_list(const uint8_t *data, uint32_t size, RDPProbeFile *out, int max) {
    FILEDESCRIPTORW *descs = NULL;
    UINT32 count = 0;
    if (cliprdr_parse_file_list(data, size, &descs, &count) != CHANNEL_RC_OK) {
        free(descs);
        return -1;
    }
    for (UINT32 i = 0; i < count && (int)i < max; i++) {
        const FILEDESCRIPTORW *d = &descs[i];
        RDPProbeFile *f = &out[i];
        memset(f, 0, sizeof(*f));
        size_t length = 0;
        while (length < ARRAYSIZE(d->cFileName) && d->cFileName[length]) length++;
        if (ConvertWCharNToUtf8(d->cFileName, length, f->name, sizeof(f->name)) < 0) f->name[0] = '\0';
        f->directory = (d->dwFlags & FD_ATTRIBUTES) && (d->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY);
        f->hasSize = (d->dwFlags & FD_FILESIZE) != 0;
        f->size = ((uint64_t)d->nFileSizeHigh << 32) | d->nFileSizeLow;
    }
    free(descs);
    return (int)count;
}
