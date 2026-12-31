/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#include "RDPCore.h"
#include "../LogPrivacy.h"
#include "RDPSound.h"
// CoreFoundation first: it defines TRUE/FALSE as 1/0 and winpr's wtypes.h only defines
// its own (true/false) when nothing did — the other order leaves both in play and clang
// flags every TRUE in the file as an ambiguous expansion.
#include <CoreFoundation/CoreFoundation.h>

#include <freerdp/freerdp.h>
#include <freerdp/client.h>
#include <freerdp/client/disp.h>
#include <freerdp/channels/disp.h>
#include <freerdp/client/cliprdr.h>
#include <freerdp/channels/cliprdr.h>
#include <freerdp/client/client_cliprdr_file.h>
#include <freerdp/utils/cliprdr_utils.h>
#include <winpr/clipboard.h>
#include <winpr/shell.h>
#include <winpr/file.h>
#include <winpr/path.h>
#include <freerdp/client/cmdline.h>   // freerdp_client_add_device_channel
#include <freerdp/channels/rdpsnd.h>  // RDPSND_CHANNEL_NAME
#include <freerdp/gdi/gdi.h>
#include <freerdp/gdi/gfx.h>
#include <freerdp/channels/rdpgfx.h>
#include <freerdp/client/rdpgfx.h>
#include <freerdp/codec/color.h>
#include <freerdp/graphics.h>
#include <freerdp/input.h>
#include <freerdp/event.h>
#include <freerdp/transport_io.h>
#include <winpr/synch.h>
#include <winpr/error.h>
#include <winpr/wlog.h>
#include <winpr/sysinfo.h>
#include <winpr/input.h>


#include <openssl/provider.h>

#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>                    // isalnum (share name sanitising)
#include <limits.h>                   // PATH_MAX
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>                   // unlink
#include <dispatch/dispatch.h>        // the diagnostic log's compressor runs on a queue
#include <fcntl.h>                    // AT_FDCWD
#include <time.h>                     // clock_gettime_nsec_np
#include <zlib.h>                     // gzip for the rotated diagnostic log

static UINT32 deviceScaleFor(int scalePercent) {
    if (scalePercent >= 180) return 180;
    if (scalePercent >= 140) return 140;
    return 100;
}

void rdpcore_init_crypto(const char *modules_dir) {
    static int done = 0;
    if (done) return;
    done = 1;
    // OpenSSL 3 moved MD4 into the "legacy" provider, and OpenSSL 4 keeps it
    // there — a separate loadable module (legacy.dylib) that is neither built
    // into libcrypto nor activated by default. NLA/CredSSP against a
    // standalone (workgroup) Windows host —
    // e.g. an EC2 Windows instance with no AD/Kerberos — authenticates with
    // NTLM, which computes the NT hash with MD4. Without the legacy provider
    // WinPR logs "Failed to initialize digest md4", the security context comes
    // back SEC_E_NO_CREDENTIALS, and the whole connection is reported as the
    // misleading ERRCONNECT_CONNECT_TRANSPORT_FAILED.
    //
    // In the packaged .app legacy.dylib is bundled under Contents/Frameworks;
    // modules_dir points there so OpenSSL can find it (its compiled-in default
    // path is the build machine's Homebrew dir, absent on the user's Mac). For
    // dev builds modules_dir is NULL and OpenSSL keeps its built-in search path.
    // Activating any provider suppresses the implicit default, so load both —
    // TLS still needs SHA-2 etc. from the default provider.
    if (modules_dir && modules_dir[0]) {
        OSSL_PROVIDER_set_default_search_path(NULL, modules_dir);
    }
    OSSL_PROVIDER_load(NULL, "legacy");
    OSSL_PROVIDER_load(NULL, "default");
}

// MARK: - Diagnostic log

// FreeRDP's file appender appends to one file for ever: with DEBUG on for months the log grew
// to gigabytes. The root logger writes through a callback appender instead, and the file is
// rotated here: at diagLogMaxBytes it becomes mRemoteNXT.1.log, the older ones move up a
// number and the one past DIAG_LOG_KEEP is deleted. The file just rotated is then gzipped in
// the background into mRemoteNXT.1.log.gz (50 MB of DEBUG log take a fifth of a second and
// come down to under 3 MB). While the log is off, the errors still let through go to stderr,
// where FreeRDP's console appender sent them.
#define DIAG_LOG_MAX_BYTES (50LL * 1024 * 1024)
enum { DIAG_LOG_KEEP = 3 };
static pthread_mutex_t diagLogLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t diagLogIdle = PTHREAD_COND_INITIALIZER;  // the compressor stopped
static FILE *diagLogFile;               // NULL while the log is off
static char diagLogStem[PATH_MAX];      // "<dir>/mRemoteNXT"
static long long diagLogBytes;          // size of the current file
static long long diagLogMaxBytes = DIAG_LOG_MAX_BYTES;  // a variable so the tests can lower it
static bool diagLogCompressing;         // the compressor is at work: nothing may move the files

// "<stem>.log" for the current file, "<stem>.<n>.log" for the older ones, then the suffix:
// "" for a plain file, ".gz" for a compressed one, ".gz.part" for one being compressed.
static void mrng_log_path(const char *stem, int index, const char *suffix, char *out, size_t size) {
    if (index == 0) snprintf(out, size, "%s.log%s", stem, suffix);
    else snprintf(out, size, "%s.%d.log%s", stem, index, suffix);
}

// Moves every old file up a number, compressed or not, the current one to .1, and deletes the
// oldest. Called with diagLogLock held, the current file closed and the compressor idle.
static void mrng_log_shift(void) {
    static const char *const forms[] = { "", ".gz" };
    char from[PATH_MAX], to[PATH_MAX];
    for (int f = 0; f < 2; f++) {
        mrng_log_path(diagLogStem, DIAG_LOG_KEEP, forms[f], to, sizeof to);
        unlink(to);
        for (int i = DIAG_LOG_KEEP - 1; i >= 1; i--) {
            mrng_log_path(diagLogStem, i, forms[f], from, sizeof from);
            mrng_log_path(diagLogStem, i + 1, forms[f], to, sizeof to);
            rename(from, to);
        }
    }
    mrng_log_path(diagLogStem, 0, "", from, sizeof from);
    mrng_log_path(diagLogStem, 1, "", to, sizeof to);
    rename(from, to);
}

// Opens the current file for appending. One already at the limit (a log from before the
// rotation existed can be gigabytes) is moved aside first, unless the compressor is at work;
// then it moves at the first line written after that. Called with diagLogLock held.
static void mrng_log_open(void) {
    char path[PATH_MAX];
    mrng_log_path(diagLogStem, 0, "", path, sizeof path);
    struct stat st;
    if (!diagLogCompressing && stat(path, &st) == 0 && st.st_size >= diagLogMaxBytes) mrng_log_shift();
    diagLogFile = fopen(path, "a");
    diagLogBytes = (diagLogFile && fstat(fileno(diagLogFile), &st) == 0) ? st.st_size : 0;
}

// Writes the open file in into the gzip file dst. False on any read or write error.
static bool mrng_log_gzip(FILE *in, const char *dst) {
    gzFile out = gzopen(dst, "wb");
    if (!out) return false;
    char buffer[64 * 1024];
    bool ok = true;
    for (;;) {
        size_t n = fread(buffer, 1, sizeof buffer, in);
        if (n > 0 && gzwrite(out, buffer, (unsigned)n) != (int)n) {
            ok = false;
            break;
        }
        // A short count is the end of the file or a read error: nothing more is read either way.
        if (n < sizeof buffer) {
            ok = !ferror(in);
            break;
        }
    }
    return gzclose(out) == Z_OK && ok;
}

// Gzips every old file still plain: the one just rotated, and whatever a quit or a crash
// left behind. The compressed copy is written as .gz.part and only renamed to .gz once
// complete (over a .gz of the same file, if a quit came between that and deleting the plain
// one), so a compression cut short loses nothing and is simply done again the next time.
// Runs on a queue with a copy of the stem; the files stay put meanwhile, as rotation waits
// for diagLogCompressing to clear.
static void mrng_log_compress(void *context) {
    char *stem = context;
    for (int i = 1; i <= DIAG_LOG_KEEP; i++) {
        char plain[PATH_MAX], gz[PATH_MAX], part[PATH_MAX];
        mrng_log_path(stem, i, "", plain, sizeof plain);
        mrng_log_path(stem, i, ".gz", gz, sizeof gz);
        mrng_log_path(stem, i, ".gz.part", part, sizeof part);
        unlink(part);
        // Read, and dated, through the descriptor it was opened with, not looked up by name again.
        FILE *in = fopen(plain, "rb");
        if (!in) continue;
        struct stat st;
        bool ok = fstat(fileno(in), &st) == 0 && mrng_log_gzip(in, part);
        fclose(in);
        if (ok) {
            // The date stays the one of the last line in it, not the one of the compression.
            struct timespec times[2] = { st.st_atimespec, st.st_mtimespec };
            utimensat(AT_FDCWD, part, times, 0);
            if (rename(part, gz) == 0) unlink(plain);
        } else {
            unlink(part);
        }
    }
    free(stem);
    pthread_mutex_lock(&diagLogLock);
    diagLogCompressing = false;
    pthread_cond_broadcast(&diagLogIdle);
    pthread_mutex_unlock(&diagLogLock);
}

// Starts the compressor unless it is already at work. Called with diagLogLock held.
static void mrng_log_compress_async(void) {
    if (diagLogCompressing) return;
    char *stem = strdup(diagLogStem);
    if (!stem) return;
    diagLogCompressing = true;
    dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), stem, mrng_log_compress);
}

// Writes a message as one line, without its private values (LogPrivacy.c). Returns how long
// the line came out.
static int mrng_log_write(FILE *out, const wLogMessage *msg) {
    int written = fprintf(out, "%s", msg->PrefixString ? msg->PrefixString : "");
    written += logprivacy_write(LOGPRIVACY_RDP, out, msg->TextString ? msg->TextString : "", msg->FormatString);
    return written + fprintf(out, "\n");
}

// WLog calls this for every message, one at a time (it holds the appender's lock meanwhile).
// It must not log through WLog itself.
static BOOL mrng_log_message(const wLogMessage *msg) {
    pthread_mutex_lock(&diagLogLock);
    FILE *out = diagLogFile ? diagLogFile : stderr;
    int written = mrng_log_write(out, msg);
    fflush(out);
    if (diagLogFile && written > 0) {
        diagLogBytes += written;
        // While the compressor works on the last one, a full file goes on growing a little:
        // rotating would move the files from under it.
        if (diagLogBytes >= diagLogMaxBytes && !diagLogCompressing) {
            fclose(diagLogFile);
            diagLogFile = NULL;
            mrng_log_shift();
            mrng_log_open();
            mrng_log_compress_async();
        }
    }
    pthread_mutex_unlock(&diagLogLock);
    return written >= 0;
}

void rdpcore_set_diagnostic_logging(int enabled, const char *dir) {
    wLog *root = WLog_GetRoot();
    if (!root) return;
    // The appender is swapped once, on the first call, which the app makes at launch before
    // any session: WLog_SetLogAppenderType frees the old appender under whichever thread is
    // writing through it at that moment.
    static bool swapped = false, hasCallback = false;
    if (!swapped) {
        swapped = true;
        wLogCallbacks callbacks = { .message = mrng_log_message };
        hasCallback = WLog_SetLogAppenderType(root, WLOG_APPENDER_CALLBACK) &&
                      WLog_ConfigureAppender(WLog_GetLogAppender(root), "callbacks", &callbacks) &&
                      WLog_OpenAppender(root);
    }
    bool on = enabled && dir && dir[0] && hasCallback;
    pthread_mutex_lock(&diagLogLock);
    if (diagLogFile) {
        fclose(diagLogFile);
        diagLogFile = NULL;
    }
    if (on) {
        snprintf(diagLogStem, sizeof diagLogStem, "%s/mRemoteNXT", dir);
        mrng_log_open();
        // A full file just moved aside, or one a quit or a crash left plain.
        mrng_log_compress_async();
    }
    pthread_mutex_unlock(&diagLogLock);
    // Off: only errors get through, to stderr (invisible in a GUI app). Not under diagLogLock,
    // which the callback takes inside WLog's own lock.
    WLog_SetLogLevel(root, on ? WLOG_DEBUG : WLOG_ERROR);
}

int rdpcore_diagnostic_log_busy(void) {
    pthread_mutex_lock(&diagLogLock);
    int busy = diagLogCompressing;
    pthread_mutex_unlock(&diagLogLock);
    return busy;
}

int rdpcore_diagnostic_log_wait_idle(double seconds) {
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(seconds * 1e9);
    pthread_mutex_lock(&diagLogLock);
    while (diagLogCompressing) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now >= deadline) break;
        uint64_t left = deadline - now;
        struct timespec wait = { .tv_sec = (time_t)(left / 1000000000u), .tv_nsec = (long)(left % 1000000000u) };
        pthread_cond_timedwait_relative_np(&diagLogIdle, &diagLogLock, &wait);
    }
    int idle = !diagLogCompressing;
    pthread_mutex_unlock(&diagLogLock);
    return idle;
}

// Custom context: must start with rdpClientContext (FreeRDP client pattern).
typedef struct {
    rdpClientContext common;
    RDPCore *core;
} mrngContext;

// What a connection lacked when FreeRDP asked for its account (RDPCore.missingAccount).
enum { MRNG_HAS_ACCOUNT, MRNG_NO_PASSWORD, MRNG_NO_USER };

struct RDPCore {
    rdpContext *context; // created by freerdp_client_context_new
    pthread_t thread;
    // Set on the main thread when the tab closes or the session is freed, and read on the
    // session thread, in its loop and in the FreeRDP callbacks it runs: atomic, so the two
    // threads never race on it.
    atomic_bool stopRequested;
    int started;

    char *host, *user, *domain, *pass;
    int port, width, height, scalePercent;
    // Windows keyboard layout id (KLID) announced to the server, 0 = say nothing.
    // Only meaningful when the client sends scancodes: the server resolves a physical
    // key position through *its* layout, so it has to be told which one we mean.
    uint32_t keyboardLayout;

    // disp/cliprdr are assigned on the RDP thread (channel connect) but read from
    // the main thread (rdpcore_resize, clipboard senders); chanLock guards them so
    // a disconnect racing a main-thread call can't dereference a torn-down context.
    pthread_mutex_t chanLock;
    DispClientContext *disp;
    CliprdrClientContext *cliprdr;
    UINT32 pendingClipboardFormat; // format of the request currently awaiting a reply
    UINT32 clipboardWantedFormat;  // latest format the remote offered
    int clipboardRequestInFlight;  // a ClientFormatDataRequest is outstanding
    int clipboardReady;            // Monitor Ready seen: safe to announce formats
    // File clipboard, Mac -> remote. `clip` is winpr's clipboard, used purely as a
    // converter: given a text/uri-list it walks the files and folders and produces the
    // FILEDESCRIPTORW array the remote expects. `fileCtx` is FreeRDP's own file-clipboard
    // helper (the one xfreerdp uses); once handed the same list it answers the remote's
    // FileContentsRequests itself, reading the local files on demand. fileFormatId is the
    // id under which "FileGroupDescriptorW" is registered — sent in our format list, and
    // what the remote asks for when it pastes.
    wClipboard *clip;
    CliprdrFileContext *fileCtx;
    UINT32 fileFormatId;
    // File clipboard, remote -> Mac: the id the SERVER gave "FileGroupDescriptorW" in its
    // latest format list (0 = the remote clipboard holds no files). Server ids are its own,
    // so this is learned from every list rather than assumed.
    UINT32 remoteFileFormatId;
    // Clipboard data locking (MS-RDPECLIP 2.2.4.6). A file list is only good while the remote
    // clipboard still holds it: copy anything — on the remote, or on the Mac, which this
    // client then announces to the remote — and every later contents request is refused.
    // A lock asks the server to keep that clipboard's data regardless. Taken when files are
    // copied, released by the app when it stops offering them. Only when both sides said so.
    bool canLockClipData;
    UINT32 nextClipDataId;
    UINT32 remoteClipDataId;   // the lock covering the latest remote file list, 0 = none
    int gfxNegotiated;             // this session advertised the graphics pipeline
    int reconnectAttempt;          // tries so far in the current automatic reconnect
    ULONGLONG reconnectedAt;       // GetTickCount64() when the last one got through, 0 = never
    bool pauseBeforeTry;           // the session that came back dropped again straight away
    bool keptDropping;             // gave up on sessions that dropped each time they came back
    int missingAccount;            // MRNG_NO_PASSWORD / MRNG_NO_USER: why it stopped signing in
    const void *lastPointer;       // last shape handed up, to skip repeats
    int certificateRejected;       // a TLS certificate was refused: the reason to report
    pTransportRWFkt writePdu;      // FreeRDP's own way to send a packet, behind mrng_write_pdu
    atomic_bool allowedWithoutTLS; // this connection has no TLS and may go on all the same
    int refusedWithoutTLS;         // a server without TLS was refused: the reason to report

    RDPCoreCallbacks cb;
    void *ctx;
};

static RDPCore *coreFromContext(rdpContext *context) {
    return ((mrngContext *)context)->core;
}

// cliprdr_file_context_init parks its own context in cliprdr->custom; ours is the one
// it was created with, one hop behind.
static RDPCore *coreFromCliprdr(CliprdrClientContext *cliprdr) {
    return (RDPCore *)cliprdr_file_context_get_context((CliprdrFileContext *)cliprdr->custom);
}

static void notifyDisconnected(RDPCore *core, const char *err, const char *reasonKey) {
    if (core->cb.onDisconnected) core->cb.onDisconnected(core->ctx, err, reasonKey);
}

// Error info codes from [MS-RDPBCGR] 2.2.5.1.1 that Windows sends when it shuts down or
// restarts with sessions open. FreeRDP has names for them only from 3.35.0 on (before that they
// were ERRINFO_UNKNOWN); with the numbers here the app builds with either.
#define MRNG_ERRINFO_SERVER_SHUTDOWN 0x00000019
#define MRNG_ERRINFO_SERVER_REBOOT 0x0000001A

// Why a session ended, as a key the app has a sentence for. Codes without one fall back to
// FreeRDP's own name for them, which at least can be searched for.
static const char *mrng_reason_key(UINT32 err) {
    switch (err) {
    case MAKE_FREERDP_ERROR(ERRINFO, MRNG_ERRINFO_SERVER_SHUTDOWN): return "RDP.Reason.ServerShutdown";
    case MAKE_FREERDP_ERROR(ERRINFO, MRNG_ERRINFO_SERVER_REBOOT): return "RDP.Reason.ServerReboot";
    case FREERDP_ERROR_RPC_INITIATED_DISCONNECT: return "RDP.Reason.ByAdmin";
    case FREERDP_ERROR_RPC_INITIATED_LOGOFF: return "RDP.Reason.LoggedOffByAdmin";
    case FREERDP_ERROR_IDLE_TIMEOUT: return "RDP.Reason.IdleTimeout";
    case FREERDP_ERROR_LOGON_TIMEOUT: return "RDP.Reason.LogonTimeout";
    case FREERDP_ERROR_DISCONNECTED_BY_OTHER_CONNECTION: return "RDP.Reason.TakenOver";
    case FREERDP_ERROR_SERVER_DENIED_CONNECTION: return "RDP.Reason.Denied";
    case FREERDP_ERROR_SERVER_INSUFFICIENT_PRIVILEGES: return "RDP.Reason.NoRights";
    case FREERDP_ERROR_SERVER_FRESH_CREDENTIALS_REQUIRED: return "RDP.Reason.FreshCredentials";
    case FREERDP_ERROR_RPC_INITIATED_DISCONNECT_BY_USER: return "RDP.Reason.DisconnectedInside";
    case FREERDP_ERROR_LOGOFF_BY_USER: return "RDP.Reason.SignedOut";
    case FREERDP_ERROR_AUTHENTICATION_FAILED:
    case FREERDP_ERROR_CONNECT_LOGON_FAILURE:
    case FREERDP_ERROR_CONNECT_WRONG_PASSWORD: return "RDP.Reason.BadCredentials";
    case FREERDP_ERROR_CONNECT_PASSWORD_EXPIRED:
    case FREERDP_ERROR_CONNECT_PASSWORD_MUST_CHANGE: return "RDP.Reason.PasswordExpired";
    case FREERDP_ERROR_CONNECT_ACCOUNT_DISABLED:
    case FREERDP_ERROR_CONNECT_ACCOUNT_RESTRICTION:
    case FREERDP_ERROR_CONNECT_ACCOUNT_LOCKED_OUT: return "RDP.Reason.AccountBlocked";
    case FREERDP_ERROR_DNS_NAME_NOT_FOUND: return "RDP.Reason.HostNotFound";
    // Despite the name, a connect "failure" is the TCP connect timing out on every address.
    case FREERDP_ERROR_CONNECT_FAILED:
    case FREERDP_ERROR_CONNECT_TRANSPORT_FAILED: return "RDP.Reason.Unreachable";
    case FREERDP_ERROR_TLS_CONNECT_FAILED: return "RDP.Reason.TLS";
    default: return NULL;
    }
}

// A session that came back has to stay up this long before its next drop starts the count of
// tries again; one that drops sooner counts as one more failed try, after the usual pause.
// Otherwise a server that takes every session and drops it straight after is reconnected to
// without pause and without end, since each try gets through. Variables so the tests can
// shorten them.
static ULONGLONG reconnectSettleMs = 30000;
static int reconnectPauseMs = 2000;   // between tries

// Whether the tab was closed or the session freed (stopRequested above).
static bool mrng_stopping(RDPCore *core) {
    return atomic_load(&core->stopRequested);
}

// Waits a little at a time, so closing the tab still ends it at once. false = closed.
static bool mrng_pause(RDPCore *core, int ms) {
    for (int waited = 0; waited < ms && !mrng_stopping(core); waited += 10) Sleep(10);
    return !mrng_stopping(core);
}

// Before each reconnect attempt: tell the app which one it is, give up once the tries are used
// up (counted across sessions that dropped again straight away), and stop when the tab
// closes. FreeRDP waits the delay returned here after an attempt that fails.
static SSIZE_T mrng_retry_dialog(freerdp *instance, const char *what, size_t current, void *userarg) {
    (void)what; (void)userarg;
    RDPCore *core = coreFromContext(instance->context);
    if (!core || mrng_stopping(core)) return -1;
    if (core->certificateRejected) return -1; // turned down by the app, not a network that failed
    (void)current; // counted here: FreeRDP versions disagree on whether it starts at 0 or 1
    const UINT32 tries = freerdp_settings_get_uint32(instance->context->settings,
                                                     FreeRDP_AutoReconnectMaxRetries);
    if (tries && core->reconnectAttempt >= (int)tries) {
        // Out of tries. When the last one got through and the session dropped again, the
        // computer does answer: what to tell is that the session keeps being closed.
        core->keptDropping = core->pauseBeforeTry;
        return -1;
    }
    core->reconnectAttempt++;
    if (core->cb.onReconnecting) core->cb.onReconnecting(core->ctx, core->reconnectAttempt);
    if (core->pauseBeforeTry) {
        core->pauseBeforeTry = false;
        if (!mrng_pause(core, reconnectPauseMs)) return -1;
    }
    return reconnectPauseMs;
}

// FreeRDP asks here for the account when the connection lacks a user name or a password, and
// only then: with both in place it goes on without a word, TLS or not (utils_auth_skip), so
// this is no place to stop at a server the account should not go to (mrng_write_pdu is). The
// app has no window to ask in, and FreeRDP's own prompt reads a terminal the app does not
// have, so a missing account ends the connection with a sentence that says what to add.
// Without NLA nothing is missing: Windows signs in on its own screen.
static BOOL mrng_authenticate_ex(freerdp *instance, char **username, char **password, char **domain,
                                 rdp_auth_reason reason) {
    (void)domain;
    RDPCore *core = coreFromContext(instance->context);
    switch (reason) {
    case AUTH_TLS:
    case AUTH_RDP:
        return TRUE;
    case AUTH_NLA:
    case AUTH_RDSTLS:
    case GW_AUTH_HTTP:
    case GW_AUTH_RDG:
    case GW_AUTH_RPC:
        if (!*password || !**password) {
            if (core) core->missingAccount = MRNG_NO_PASSWORD;
            return FALSE;
        }
        if (!*username || !**username) {
            if (core) core->missingAccount = MRNG_NO_USER;
            return FALSE;
        }
        return TRUE;
    default:
        return FALSE;   // a smart card or FIDO PIN, which the app does not offer
    }
}

// The sentence for a connection that ended on FreeRDP's error err: what the connection
// lacked, or the certificate or the server it refused, when that is why it stopped, else the
// error's own.
static const char *mrng_end_key(RDPCore *core, UINT32 err) {
    if (core->certificateRejected) return "RDP.Reason.CertificateRejected";
    if (core->refusedWithoutTLS) return "RDP.Reason.NoTLS";
    switch (core->missingAccount) {
    case MRNG_NO_PASSWORD: return "RDP.Reason.NoPassword";
    case MRNG_NO_USER: return "RDP.Reason.NoUser";
    default: return mrng_reason_key(err);
    }
}

static BOOL mrng_window_events(freerdp *instance) {
    RDPCore *core = coreFromContext(instance->context);
    return core && !mrng_stopping(core);
}

// MARK: - Update / graphics

static BOOL mrng_begin_paint(rdpContext *context) { (void)context; return TRUE; }

static BOOL mrng_end_paint(rdpContext *context) {
    rdpGdi *gdi = context->gdi;
    if (!gdi || !gdi->primary_buffer) return TRUE;
    RDPCore *core = coreFromContext(context);
    if (core->cb.onImage)
        core->cb.onImage(core->ctx, gdi->primary_buffer, (int)gdi->width, (int)gdi->height, (int)gdi->stride);
    return TRUE;
}

static BOOL mrng_desktop_resize(rdpContext *context) {
    rdpSettings *s = context->settings;
    UINT32 w = freerdp_settings_get_uint32(s, FreeRDP_DesktopWidth);
    UINT32 h = freerdp_settings_get_uint32(s, FreeRDP_DesktopHeight);
    if (!gdi_resize(context->gdi, w, h)) return FALSE;
    RDPCore *core = coreFromContext(context);
    if (core->cb.onConnected) core->cb.onConnected(core->ctx, (int)w, (int)h);
    return TRUE;
}

// MARK: - Channels (disp for live resize)

// MARK: - Clipboard (cliprdr)

// Monitor Ready is the point where the clipboard handshake actually opens. Per
// MS-RDPECLIP the client answers with its OWN capabilities and then a format list;
// skipping the capabilities leaves the server without our long-format-name support
// and it then never announces its own clipboard (nothing can be copied from Windows).
// Announcing before this arrives is a protocol violation, so this is also what flips
// clipboardReady on for rdpcore_clipboard_announce().
static UINT mrng_cliprdr_monitor_ready(CliprdrClientContext *cliprdr, const CLIPRDR_MONITOR_READY *e) {
    (void)e;
    RDPCore *core = coreFromCliprdr(cliprdr);

    CLIPRDR_GENERAL_CAPABILITY_SET general = {0};
    general.capabilitySetType = CB_CAPSTYPE_GENERAL;
    general.capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN;
    general.version = CB_CAPS_VERSION_2;
    // Long format names, plus file streaming when the server offered it in its own
    // capabilities (current_flags answers 0 otherwise, so we never claim what the
    // other side cannot use). FileGroupDescriptorW is a named format, which is why
    // long names were needed in the first place.
    general.generalFlags = CB_USE_LONG_FORMAT_NAMES | cliprdr_file_context_current_flags(core->fileCtx);
    // Locking, when the server offers it. The helper already answers the server's locks for
    // files going the other way, so announcing it changes nothing on that side.
    core->canLockClipData = (cliprdr_file_context_remote_get_flags(core->fileCtx) & CB_CAN_LOCK_CLIPDATA) != 0;
    if (core->canLockClipData) general.generalFlags |= CB_CAN_LOCK_CLIPDATA;
    CLIPRDR_CAPABILITIES caps = {0};
    caps.cCapabilitiesSets = 1;
    caps.capabilitySets = (CLIPRDR_CAPABILITY_SET *)&general;
    UINT rc = cliprdr->ClientCapabilities(cliprdr, &caps);
    if (rc != CHANNEL_RC_OK) return rc;

    CLIPRDR_FORMAT_LIST list = {0};
    rc = cliprdr->ClientFormatList(cliprdr, &list);

    // The pasteboard poll retries until this is set, so whatever is already on the
    // local clipboard gets offered as soon as the channel is legitimately open.
    pthread_mutex_lock(&core->chanLock);
    core->clipboardReady = 1;
    pthread_mutex_unlock(&core->chanLock);
    return rc;
}

// The server's capabilities arrive before Monitor Ready. The file helper keeps the
// remote's flags: they decide whether files can be offered at all, and how the file
// list is serialised (huge-file support changes the layout).
static UINT mrng_cliprdr_server_capabilities(CliprdrClientContext *cliprdr, const CLIPRDR_CAPABILITIES *caps) {
    RDPCore *core = coreFromCliprdr(cliprdr);
    cliprdr_file_context_remote_set_flags(core->fileCtx, 0);
    const BYTE *p = (const BYTE *)caps->capabilitySets;
    for (UINT32 i = 0; i < caps->cCapabilitiesSets; i++) {
        const CLIPRDR_CAPABILITY_SET *set = (const CLIPRDR_CAPABILITY_SET *)p;
        if (set->capabilitySetType == CB_CAPSTYPE_GENERAL) {
            const CLIPRDR_GENERAL_CAPABILITY_SET *g = (const CLIPRDR_GENERAL_CAPABILITY_SET *)set;
            cliprdr_file_context_remote_set_flags(core->fileCtx, g->generalFlags);
        }
        p += set->capabilitySetLength;
    }
    return CHANNEL_RC_OK;
}

// Issue a single data request and mark it in flight. pendingClipboardFormat then
// always matches the one response we're waiting for.
static void mrng_cliprdr_issue_request(CliprdrClientContext *cliprdr, RDPCore *core, UINT32 fmt) {
    core->clipboardRequestInFlight = 1;
    core->pendingClipboardFormat = fmt;
    CLIPRDR_FORMAT_DATA_REQUEST req = {0};
    req.requestedFormatId = fmt;
    cliprdr->ClientFormatDataRequest(cliprdr, &req);
}

// Remote copied something: ack the list, report the formats, and fetch the best one
// (text preferred, else image). Only one request is outstanding at a time so a
// response is never attributed to a format from a later, overlapping list.
static UINT mrng_cliprdr_server_format_list(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_LIST *fl) {
    RDPCore *core = coreFromCliprdr(cliprdr);
    // A new remote clipboard invalidates whatever file state the helper held for the
    // previous one.
    cliprdr_file_context_notify_new_server_format_list(core->fileCtx);
    bool hasText = false;
    UINT32 imageFormat = 0; // prefer CF_DIB, fall back to CF_DIBV5 if that's all the server offers
    UINT32 fileFormat = 0;  // the server's id for FileGroupDescriptorW, a named format
    for (UINT32 i = 0; i < fl->numFormats; i++) {
        UINT32 id = fl->formats[i].formatId;
        const char *name = fl->formats[i].formatName;
        if (id == CF_UNICODETEXT) hasText = true;
        else if (id == CF_DIB) imageFormat = CF_DIB;
        else if (id == CF_DIBV5 && imageFormat == 0) imageFormat = CF_DIBV5;
        else if (name && strcmp(name, "FileGroupDescriptorW") == 0) fileFormat = id;
    }
    core->remoteFileFormatId = fileFormat;
    CLIPRDR_FORMAT_LIST_RESPONSE resp = {0};
    resp.common.msgFlags = CB_RESPONSE_OK;
    cliprdr->ClientFormatListResponse(cliprdr, &resp);

    // Lock a file list the moment it is announced, before anything is read from it. Older
    // locks stay: the app still offers the previous copy and releases it itself.
    core->remoteClipDataId = 0;
    // Only when the files are what gets fetched (text wins when both are offered, see below):
    // a lock nobody will release would pin the remote's data for the rest of the session.
    if (fileFormat && !hasText && core->canLockClipData) {
        CLIPRDR_LOCK_CLIPBOARD_DATA lock = {0};
        lock.clipDataId = ++core->nextClipDataId;
        if (lock.clipDataId == 0) lock.clipDataId = ++core->nextClipDataId; // 0 means "none" here
        if (cliprdr->ClientLockClipboardData(cliprdr, &lock) == CHANNEL_RC_OK)
            core->remoteClipDataId = lock.clipDataId;
    }

    if (core->cb.onClipboardRemoteFormats)
        core->cb.onClipboardRemoteFormats(core->ctx, hasText, imageFormat != 0);

    // Text first: Outlook, for one, offers a message as text AND as a file, and a paste in
    // a text field expects the text. Explorer offers files with no text at all. The file
    // list itself is small — names and sizes; no file's contents move until a paste asks.
    UINT32 want = hasText ? CF_UNICODETEXT : (fileFormat ? fileFormat : imageFormat);
    core->clipboardWantedFormat = want;
    if (want && !core->clipboardRequestInFlight)
        mrng_cliprdr_issue_request(cliprdr, core, want);
    return CHANNEL_RC_OK;
}

// The remote's file list (MS-RDPECLIP CLIPRDR_FILELIST) handed up as plain structs, so the
// app layer needs neither winpr's FILEDESCRIPTORW nor its parser.
static void mrng_report_remote_files(RDPCore *core, const BYTE *data, UINT32 size) {
    if (!core->cb.onClipboardRemoteFiles || !data || !size) return;
    FILEDESCRIPTORW *descs = NULL;
    UINT32 count = 0;
    if (cliprdr_parse_file_list(data, size, &descs, &count) != CHANNEL_RC_OK || count == 0) {
        free(descs);
        return;
    }
    RDPCoreRemoteFile *files = calloc(count, sizeof(RDPCoreRemoteFile));
    if (files) {
        for (UINT32 i = 0; i < count; i++) {
            const FILEDESCRIPTORW *d = &descs[i];
            RDPCoreRemoteFile *f = &files[i];
            for (size_t k = 0; k < 259 && d->cFileName[k]; k++) f->name[k] = (uint16_t)d->cFileName[k];
            // Attributes are only meaningful when the descriptor says it carries them.
            f->isDirectory = (d->dwFlags & FD_ATTRIBUTES) && (d->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY);
            f->hasSize = (d->dwFlags & FD_FILESIZE) != 0;
            f->size = ((uint64_t)d->nFileSizeHigh << 32) | d->nFileSizeLow;
            f->hasWriteTime = (d->dwFlags & FD_WRITESTIME) != 0;
            f->writeTime = ((uint64_t)d->ftLastWriteTime.dwHighDateTime << 32) | d->ftLastWriteTime.dwLowDateTime;
        }
        core->cb.onClipboardRemoteFiles(core->ctx, files, count, core->remoteClipDataId);
        free(files);
    }
    free(descs);
}

// The remote answered one of our file-contents requests.
static UINT mrng_cliprdr_server_file_contents_response(CliprdrClientContext *cliprdr,
                                                       const CLIPRDR_FILE_CONTENTS_RESPONSE *r) {
    RDPCore *core = coreFromCliprdr(cliprdr);
    bool ok = (r->common.msgFlags & CB_RESPONSE_OK) != 0;
    if (core->cb.onClipboardFileContents)
        core->cb.onClipboardFileContents(core->ctx, r->streamId, ok,
                                         ok ? r->requestedData : NULL, ok ? r->cbRequested : 0);
    return CHANNEL_RC_OK;
}

// Remote pasted (asked for our clipboard): hand the format id to the app, which
// answers asynchronously via rdpcore_clipboard_provide().
static UINT mrng_cliprdr_server_format_data_request(CliprdrClientContext *cliprdr,
                                                     const CLIPRDR_FORMAT_DATA_REQUEST *req) {
    RDPCore *core = coreFromCliprdr(cliprdr);
    if (core->fileFormatId && req->requestedFormatId == core->fileFormatId) {
        if (core->cb.onClipboardFilesRequested) core->cb.onClipboardFilesRequested(core->ctx);
        else rdpcore_clipboard_provide(core, NULL, 0);
        return CHANNEL_RC_OK;
    }
    if (core->cb.onClipboardDataRequested)
        core->cb.onClipboardDataRequested(core->ctx, req->requestedFormatId);
    return CHANNEL_RC_OK;
}

// Remote delivered the data we requested -> push it to the local pasteboard.
static UINT mrng_cliprdr_server_format_data_response(CliprdrClientContext *cliprdr,
                                                     const CLIPRDR_FORMAT_DATA_RESPONSE *resp) {
    RDPCore *core = coreFromCliprdr(cliprdr);
    bool ok = (resp->common.msgFlags & CB_RESPONSE_OK) != 0;
    if (ok && core->remoteFileFormatId && core->pendingClipboardFormat == core->remoteFileFormatId) {
        mrng_report_remote_files(core, resp->requestedFormatData, resp->common.dataLen);
    } else if (ok && core->cb.onClipboardRemoteData) {
        core->cb.onClipboardRemoteData(core->ctx, core->pendingClipboardFormat,
                                       resp->requestedFormatData, resp->common.dataLen);
    }
    // Request complete. If the remote offered a different format meanwhile, fetch it now.
    core->clipboardRequestInFlight = 0;
    if (core->clipboardWantedFormat && core->clipboardWantedFormat != core->pendingClipboardFormat)
        mrng_cliprdr_issue_request(cliprdr, core, core->clipboardWantedFormat);
    return CHANNEL_RC_OK;
}

static void on_channel_connected(void *context, const ChannelConnectedEventArgs *e) {
    rdpContext *ctx = (rdpContext *)context;
    if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
        // cliprdr is a STATIC (SVC) channel — same PubSub event, _SVC_ name macro.
        RDPCore *core = coreFromContext(ctx);
        CliprdrClientContext *c = (CliprdrClientContext *)e->pInterface;
        // The helper takes c->custom for itself and hooks the file-contents and lock
        // callbacks; ours are set after it, on the same context.
        cliprdr_file_context_init(core->fileCtx, c);
        // Ours: without FUSE the helper leaves this one alone, and it is the half that
        // carries files from the remote to the Mac.
        c->ServerFileContentsResponse = mrng_cliprdr_server_file_contents_response;
        c->ServerCapabilities = mrng_cliprdr_server_capabilities;
        c->MonitorReady = mrng_cliprdr_monitor_ready;
        c->ServerFormatList = mrng_cliprdr_server_format_list;
        c->ServerFormatDataRequest = mrng_cliprdr_server_format_data_request;
        c->ServerFormatDataResponse = mrng_cliprdr_server_format_data_response;
        pthread_mutex_lock(&core->chanLock);
        core->cliprdr = c;
        pthread_mutex_unlock(&core->chanLock);
        return;
    }
    if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
        RDPCore *core = coreFromContext(ctx);
        pthread_mutex_lock(&core->chanLock);
        core->disp = (DispClientContext *)e->pInterface;
        pthread_mutex_unlock(&core->chanLock);
        // Re-apply the latest requested desktop size now that the Display Control
        // channel is up. A session restored on launch connects while its view is
        // still tiny (min 640x480), then the view lays out full-size and calls
        // rdpcore_resize BEFORE this channel exists — that resize updates
        // core->width/height but can't be sent yet, so the desktop would stay
        // stuck small. Flush it here once disp is available.
        rdpcore_resize(core, core->width, core->height, core->scalePercent);
    } else if (strcmp(e->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
        // Wire the GFX pipeline to gdi -> codec updates (H264/progressive) land in the framebuffer.
        if (ctx->gdi) gdi_graphics_pipeline_init(ctx->gdi, (RdpgfxClientContext *)e->pInterface);
    }
}

static void on_channel_disconnected(void *context, const ChannelDisconnectedEventArgs *e) {
    rdpContext *ctx = (rdpContext *)context;
    RDPCore *core = coreFromContext(ctx);
    if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
        pthread_mutex_lock(&core->chanLock);
        core->disp = NULL;
        pthread_mutex_unlock(&core->chanLock);
    } else if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
        pthread_mutex_lock(&core->chanLock);
        if (core->cliprdr) cliprdr_file_context_uninit(core->fileCtx, core->cliprdr);
        core->cliprdr = NULL;
        core->clipboardReady = 0;
        core->remoteFileFormatId = 0;
        pthread_mutex_unlock(&core->chanLock);
        if (core->cb.onClipboardChannelClosed) core->cb.onClipboardChannelClosed(core->ctx);
    } else if (strcmp(e->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
        if (ctx->gdi) gdi_graphics_pipeline_uninit(ctx->gdi, (RdpgfxClientContext *)e->pInterface);
    }
}

// MARK: - Instance lifecycle callbacks

static BOOL mrng_pre_connect(freerdp *instance) {
    // The client/common layer wires the channels itself (LoadChannels) -> no need to call load_addins manually.
    (void)instance;
    return TRUE;
}

// MARK: - Mouse pointer
//
// Without these the remote pointer is simply dropped: the desktop image never contains it
// (the server sends the shape out of band, expecting the client to draw it), so the Mac
// arrow stays an arrow no matter what is under it — no resize arrows on a window edge, no
// I-beam over text, no drag feedback in Explorer.

typedef struct {
    rdpPointer base;
    BYTE *bgra;      // straight alpha, width*height*4
    UINT32 length;
} mrngPointer;

static BOOL mrng_pointer_new(rdpContext *context, rdpPointer *pointer) {
    mrngPointer *p = (mrngPointer *)pointer;
    if (pointer->width == 0 || pointer->height == 0) return TRUE;

    const UINT32 stride = pointer->width * 4;
    p->length = stride * pointer->height;
    p->bgra = calloc(1, p->length);
    if (!p->bgra) return FALSE;

    // Turns the RDP AND/XOR mask pair into straight BGRA, whatever the source depth.
    if (!freerdp_image_copy_from_pointer_data(p->bgra, PIXEL_FORMAT_BGRA32, stride, 0, 0,
                                              pointer->width, pointer->height,
                                              pointer->xorMaskData, pointer->lengthXorMask,
                                              pointer->andMaskData, pointer->lengthAndMask,
                                              pointer->xorBpp, &context->gdi->palette)) {
        free(p->bgra);
        p->bgra = NULL;
        return FALSE;
    }
    return TRUE;
}

static void mrng_pointer_free(rdpContext *context, rdpPointer *pointer) {
    RDPCore *core = coreFromContext(context);
    if (core->lastPointer == (const void *)pointer) core->lastPointer = NULL;
    mrngPointer *p = (mrngPointer *)pointer;
    free(p->bgra);
    p->bgra = NULL;
}

static BOOL mrng_pointer_set(rdpContext *context, rdpPointer *pointer) {
    mrngPointer *p = (mrngPointer *)pointer;
    RDPCore *core = coreFromContext(context);
    if (!p->bgra || !core->cb.onCursorShape) return TRUE;
    // FreeRDP re-sets the same pointer constantly — 403 calls for 65 distinct shapes in
    // one session. Rebuilding an NSCursor that often is pure waste, and the cursor-rect
    // invalidation it used to trigger was fighting the mouse during a drag.
    if (core->lastPointer == (const void *)pointer) return TRUE;
    core->lastPointer = (const void *)pointer;
    core->cb.onCursorShape(core->ctx, p->bgra, (int)pointer->width, (int)pointer->height,
                           (int)pointer->xPos, (int)pointer->yPos);
    return TRUE;
}

static BOOL mrng_pointer_set_null(rdpContext *context) {
    RDPCore *core = coreFromContext(context);
    core->lastPointer = NULL;
    if (core->cb.onCursorHidden) core->cb.onCursorHidden(core->ctx);
    return TRUE;
}

static BOOL mrng_pointer_set_default(rdpContext *context) {
    RDPCore *core = coreFromContext(context);
    core->lastPointer = NULL;
    if (core->cb.onCursorDefault) core->cb.onCursorDefault(core->ctx);
    return TRUE;
}

// The server moving the pointer itself (rare — only when it warps the cursor). Ignored:
// the pointer belongs to the Mac, and letting the remote move it would fight the user.
static BOOL mrng_pointer_set_position(rdpContext *context, UINT32 x, UINT32 y) {
    (void)context; (void)x; (void)y;
    return TRUE;
}

static BOOL mrng_post_connect(freerdp *instance) {
    if (!gdi_init(instance, PIXEL_FORMAT_BGRA32)) return FALSE;

    rdpPointer pointer = {0};
    pointer.size = sizeof(mrngPointer);
    pointer.New = mrng_pointer_new;
    pointer.Free = mrng_pointer_free;
    pointer.Set = mrng_pointer_set;
    pointer.SetNull = mrng_pointer_set_null;
    pointer.SetDefault = mrng_pointer_set_default;
    pointer.SetPosition = mrng_pointer_set_position;
    graphics_register_pointer(instance->context->graphics, &pointer);
    rdpContext *context = instance->context;
    context->update->BeginPaint = mrng_begin_paint;
    context->update->EndPaint = mrng_end_paint;
    context->update->DesktopResize = mrng_desktop_resize;
    RDPCore *core = coreFromContext(context);
    if (core->cb.onConnected)
        core->cb.onConnected(core->ctx, (int)context->gdi->width, (int)context->gdi->height);

    // Spot a server too old for the graphics pipeline. By now the server's core data has
    // been parsed and EarlyCapabilityFlags holds ITS flags (gcc_read_server_core_data
    // overwrites the client's). RNS_UD_SC_EDGE_ACTIONS_SUPPORTED_V2 arrived with Windows
    // 10 / Server 2016, so its absence means an older host — and on Server 2012 R2 EGFX
    // negotiates, opens its channel, then paints nothing but a few stray fragments, which
    // looks exactly like a black screen. Nothing can be changed for this connection: the
    // pipeline was advertised in the client core data long before the server answered. So
    // tell the app layer, which remembers the host and reconnects on the legacy path.
    if (core->gfxNegotiated && core->cb.onLegacyGraphicsSuggested) {
        const UINT32 serverCaps = freerdp_settings_get_uint32(context->settings,
                                                              FreeRDP_EarlyCapabilityFlags);
        if (!(serverCaps & RNS_UD_SC_EDGE_ACTIONS_SUPPORTED_V2)) {
            WLog_INFO("com.mrng.core",
                      "server predates Windows 10/2016 (early caps 0x%08x) — "
                      "reconnecting without the graphics pipeline", serverCaps);
            core->cb.onLegacyGraphicsSuggested(core->ctx);
        }
    }
    return TRUE;
}

static void mrng_post_disconnect(freerdp *instance) { gdi_free(instance); }

// Certificate checking is left to the app (ExternalCertificateManagement): FreeRDP hands
// over the full chain and uses neither its own trust store nor its known_hosts file. The app
// checks the chain against the system's trust settings and remembers what the user accepted
// (RDPCertificateTrust). Return values: 1 = accept and store, 2 = accept for this session,
// 0 = reject. Storing is the app's business, so acceptance is always 2; FreeRDP still
// remembers the accepted certificate for the life of this connection, so an automatic
// reconnect to the same certificate does not ask again.
static int mrng_verify_x509(freerdp *instance, const BYTE *data, size_t length,
                            const char *hostname, UINT16 port, DWORD flags) {
    RDPCore *core = coreFromContext(instance->context);
    // Refused once already: FreeRDP may retry the same gateway over another transport
    // (RDG over HTTP, then RPC); do not ask the same question again.
    if (core && core->certificateRejected) return 0;
    if (!core || !core->cb.onVerifyCertificate || !data || !length) {
        if (core) core->certificateRejected = 1;
        return 0;
    }
    // data is PEM text but not guaranteed to be NUL-terminated.
    char *pem = calloc(length + 1, 1);
    if (!pem) return 0;
    memcpy(pem, data, length);
    const bool ok = core->cb.onVerifyCertificate(core->ctx, pem, hostname ? hostname : "",
                                                 port, (uint32_t)flags);
    free(pem);
    if (!ok) core->certificateRejected = 1;
    return ok ? 2 : 0;
}

// MARK: - A server without TLS

// FreeRDP_SelectedProtocol after a negotiation that ended without TLS and without NLA:
// PROTOCOL_RDP in MS-RDPBCGR 2.2.1.2.1, which FreeRDP's public headers do not have.
#define MRNG_PROTOCOL_RDP 0

// The session this thread runs; NULL on every other thread.
static _Thread_local RDPCore *sessionOfThisThread;

// Whether the connection goes on to a server that has no TLS. Asked on the session's thread.
static bool mrng_go_on_without_tls(RDPCore *core) {
    // Refused already: FreeRDP still says goodbye to a server it leaves, and that does not go
    // out either.
    if (core->refusedWithoutTLS) return false;
    rdpSettings *s = core->context->settings;
    WLog_WARN("com.mrng.core", "the server has no TLS, only RDP's own encryption");
    // The name and the port the certificate would have been asked about.
    const char *host = freerdp_settings_get_server_name(s);
    const UINT16 port = (UINT16)freerdp_settings_get_uint32(s, FreeRDP_ServerPort);
    if (core->cb.onServerWithoutTLS && core->cb.onServerWithoutTLS(core->ctx, host ? host : "", port)) {
        atomic_store(&core->allowedWithoutTLS, true);
        return true;
    }
    core->refusedWithoutTLS = 1;
    // Turned down here, not a failure of the network: FreeRDP does not try again after this one.
    freerdp_set_last_error_log(core->context, FREERDP_ERROR_CONNECT_CANCELLED);
    return false;
}

// Every packet FreeRDP sends goes through here. When a server has no TLS, FreeRDP falls back to
// RDP's own old encryption and signs in, without asking anyone and without a certificate to
// judge. So the first packet after the negotiation waits here for the app's answer; all that has
// left by then is the opening request, which has the user name in it with any server. A new
// connection, after a drop or a redirection, starts with an opening request of its own, and
// an earlier yes does not count for it: another computer may be answering by then.
static int mrng_write_pdu(rdpTransport *transport, wStream *s) {
    rdpContext *context = transport_get_context(transport);
    RDPCore *core = coreFromContext(context);
    if (freerdp_get_state(context) <= CONNECTION_STATE_NEGO) {
        atomic_store(&core->allowedWithoutTLS, false);
    } else if (!atomic_load(&core->allowedWithoutTLS) &&
               freerdp_settings_get_uint32(context->settings, FreeRDP_SelectedProtocol) == MRNG_PROTOCOL_RDP) {
        // Mouse and keyboard come from the main thread, which is where the app shows the
        // question. FreeRDP holds them back until the desktop is up; one that slips past it
        // is dropped here, never waited with.
        if (sessionOfThisThread != core || !mrng_go_on_without_tls(core)) return -1;
    }
    return core->writePdu(transport, s);
}

// Puts mrng_write_pdu in FreeRDP's table of transport functions. false = it is not there, and
// the session must not start.
static bool mrng_watch_what_is_sent(RDPCore *core) {
    const rdpTransportIo *own = freerdp_get_io_callbacks(core->context);
    if (!own || !own->WritePdu) return false;
    core->writePdu = own->WritePdu;
    rdpTransportIo io = *own;   // a copy: FreeRDP frees its table before it takes the new one
    io.WritePdu = mrng_write_pdu;
    return freerdp_set_io_callbacks(core->context, &io);
}

// MARK: - Client entry points

// A message from the RD Gateway. Without this callback FreeRDP accepts every one unseen,
// terms of use included.
static BOOL mrng_present_gateway_message(freerdp *instance, UINT32 type, BOOL isDisplayMandatory,
                                         BOOL isConsentMandatory, size_t length,
                                         const WCHAR *message) {
    (void)type;
    // Neither to be shown nor to be agreed to: mstsc lets these pass silently as well.
    if (!isDisplayMandatory && !isConsentMandatory) return TRUE;
    RDPCore *core = coreFromContext(instance->context);
    if (!core || !core->cb.onGatewayMessage) return TRUE;
    // length is in bytes (the gateway's own length field), not in characters.
    char *text = (message && length) ? ConvertWCharNToUtf8Alloc(message, length / sizeof(WCHAR), NULL)
                                     : NULL;
    const bool ok = core->cb.onGatewayMessage(core->ctx, isConsentMandatory, text ? text : "");
    free(text);
    return ok ? TRUE : FALSE;
}

static void *thread_proc(void *arg) {
    RDPCore *core = (RDPCore *)arg;
    freerdp *instance = core->context->instance;
    sessionOfThisThread = core;

    if (!freerdp_connect(instance)) {
        UINT32 err = freerdp_get_last_error(core->context);
        const char *name = freerdp_get_last_error_name(err);
        char msg[256];
        snprintf(msg, sizeof(msg), "Connection failed: %s", name ? name : "unknown");
        // A missing account, or a server without TLS, is said in full by the sentence;
        // FreeRDP's code for it, ERRCONNECT_CONNECT_CANCELLED, would only suggest someone
        // cancelled.
        const bool said = core->missingAccount || core->refusedWithoutTLS;
        notifyDisconnected(core, said ? NULL : msg, mrng_end_key(core, err));
        return NULL;
    }

    rdpContext *context = core->context;
    for (;;) {
        while (!mrng_stopping(core) && !freerdp_shall_disconnect_context(context)) {
            HANDLE handles[64];
            DWORD n = freerdp_get_event_handles(context, handles, 64);
            if (n == 0) break;
            DWORD st = WaitForMultipleObjects(n, handles, FALSE, 200);
            if (st == WAIT_FAILED) break;
            if (!freerdp_check_event_handles(context)) break;
        }
        if (mrng_stopping(core)) break;
        // The session was sent on to a server that was then refused: not a drop.
        if (core->refusedWithoutTLS) break;
        // A dropped network is worth another try; anything the server said on purpose —
        // logoff, taken over, idle limit — is not, and client_auto_reconnect_ex tells them
        // apart by the error info the server sent.
        const UINT32 info = freerdp_error_info(instance);
        if (info != ERRINFO_SUCCESS && info != ERRINFO_GRAPHICS_SUBSYSTEM_FAILED) break;
        // A session that came back and dropped again straight away is one more failed try;
        // any other drop starts the count again.
        if (core->reconnectedAt && GetTickCount64() - core->reconnectedAt < reconnectSettleMs) {
            core->pauseBeforeTry = true;
        } else {
            core->reconnectAttempt = 0;
            if (core->cb.onReconnecting) core->cb.onReconnecting(core->ctx, 0);
        }
        if (!client_auto_reconnect_ex(instance, mrng_window_events)) break;
        core->reconnectedAt = GetTickCount64();
        WLog_INFO("com.mrng.core", "reconnected");
    }

    freerdp_disconnect(instance);

    // Report the reason: nothing if the user closed it, otherwise why it ended.
    const char *msg = NULL;
    const char *key = NULL;
    char buf[256];
    if (!mrng_stopping(core)) {
        UINT32 err = freerdp_get_last_error(core->context);
        key = core->keptDropping ? "RDP.Reason.Closed" : mrng_end_key(core, err);
        if (core->refusedWithoutTLS) {
            msg = NULL;   // the sentence says it all, as above
        } else if (err != FREERDP_ERROR_SUCCESS) {
            const char *name = freerdp_get_last_error_name(err);
            // A code FreeRDP has no name for comes back as ERRINFO_UNKNOWN; the number is
            // what can be looked up in [MS-RDPBCGR].
            snprintf(buf, sizeof(buf), "Disconnected: %s (0x%08X)", name ? name : "unknown",
                     (unsigned)(err & 0xFFFF));
            msg = buf;
        } else {
            msg = "Session closed (possibly taken over by another connection).";
            key = "RDP.Reason.Closed";
        }
    }
    notifyDisconnected(core, msg, key);
    return NULL;
}

static BOOL mrng_client_global_init(void) { return TRUE; }
static void mrng_client_global_uninit(void) {}

static BOOL mrng_client_new(freerdp *instance, rdpContext *context) {
    (void)context;
    instance->PreConnect = mrng_pre_connect;
    instance->PostConnect = mrng_post_connect;
    instance->PostDisconnect = mrng_post_disconnect;
    instance->VerifyX509Certificate = mrng_verify_x509;
    instance->PresentGatewayMessage = mrng_present_gateway_message;
    instance->RetryDialog = mrng_retry_dialog;
    instance->AuthenticateEx = mrng_authenticate_ex;
    PubSub_SubscribeChannelConnected(context->pubSub, on_channel_connected);
    PubSub_SubscribeChannelDisconnected(context->pubSub, on_channel_disconnected);
    return TRUE;
}

static void mrng_client_free(freerdp *instance, rdpContext *context) {
    (void)instance; (void)context;
}

static int mrng_client_start(rdpContext *context) {
    RDPCore *core = coreFromContext(context);
    if (core->started) return 0;
    core->started = 1;
    pthread_create(&core->thread, NULL, thread_proc, core);
    return 0;
}

static int mrng_client_stop(rdpContext *context) {
    RDPCore *core = coreFromContext(context);
    atomic_store(&core->stopRequested, true);
    freerdp_abort_connect_context(context);
    return 0;
}

// MARK: - Public API

static char *dupstr(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *p = malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

/// freerdp_new sets the umask of the whole process to 077 and leaves it there: from the first
/// session on, what the app saved, and what the shells it started made, could be read by this
/// account alone. It is put back here. FreeRDP's own folder, where it keeps the licences
/// servers give it, is made before that, so that it stays private.
static rdpContext *new_context(const RDP_CLIENT_ENTRY_POINTS *ep) {
    const mode_t mask = umask(S_IRWXG | S_IRWXO);
    rdpContext *context = freerdp_client_context_new(ep);
    const char *folder = context ? freerdp_settings_get_string(context->settings, FreeRDP_ConfigPath) : NULL;
    if (folder && !winpr_PathFileExists(folder)) (void)winpr_PathMakePath(folder, NULL);
    umask(mask);
    return context;
}

RDPCore *rdpcore_create(const char *host, int port, const char *user,
                        const char *domain, const char *pass,
                        int width, int height, int scalePercent,
                        const char *sharePath, int useLegacyGraphics,
                        RDPCoreCallbacks cb, void *ctx) {
    RDPCore *core = calloc(1, sizeof(RDPCore));
    if (!core) return NULL;
    atomic_init(&core->stopRequested, false);
    pthread_mutex_init(&core->chanLock, NULL);
    core->clip = ClipboardCreate();
    core->fileCtx = cliprdr_file_context_new(core);
    if (!core->clip || !core->fileCtx) {
        // Without both there is no clipboard at all: the helper owns cliprdr->custom, so
        // the text and image paths would have nothing to find the core through.
        if (core->fileCtx) cliprdr_file_context_free(core->fileCtx);
        if (core->clip) ClipboardDestroy(core->clip);
        pthread_mutex_destroy(&core->chanLock);
        free(core);
        return NULL;
    }
    // winpr registers the file formats only when it was built with its file subsystem;
    // an id of 0 means it was not, and files are simply never announced.
    core->fileFormatId = ClipboardGetFormatId(core->clip, "FileGroupDescriptorW");
    cliprdr_file_context_set_locally_available(core->fileCtx, core->fileFormatId != 0);
    core->host = dupstr(host);
    core->user = dupstr(user);
    core->domain = dupstr(domain);
    core->pass = dupstr(pass);
    core->port = port > 0 ? port : 3389;
    core->width = width > 0 ? width : 1280;
    core->height = height > 0 ? height : 800;
    core->scalePercent = (scalePercent >= 100 && scalePercent <= 500) ? scalePercent : 100;
    core->cb = cb;
    core->ctx = ctx;

    RDP_CLIENT_ENTRY_POINTS ep;
    memset(&ep, 0, sizeof(ep));
    ep.Size = sizeof(ep);
    ep.Version = RDP_CLIENT_INTERFACE_VERSION;
    ep.ContextSize = sizeof(mrngContext);
    ep.GlobalInit = mrng_client_global_init;
    ep.GlobalUninit = mrng_client_global_uninit;
    ep.ClientNew = mrng_client_new;
    ep.ClientFree = mrng_client_free;
    ep.ClientStart = mrng_client_start;
    ep.ClientStop = mrng_client_stop;

    rdpContext *context = new_context(&ep);
    if (!context) {
        free(core->host); free(core->user); free(core->domain); free(core->pass);
        free(core);
        return NULL;
    }
    ((mrngContext *)context)->core = core;
    core->context = context;
    atomic_init(&core->allowedWithoutTLS, false);
    if (!mrng_watch_what_is_sent(core)) {
        rdpcore_free(core);
        return NULL;
    }
    // Creating the context put FreeRDP's own add-in lookup back in place; ours sends rdpsnd
    // to the AudioQueue backend and everything else on to FreeRDP's.
    rdpsound_register_provider();

    rdpSettings *s = context->settings;
    freerdp_settings_set_string(s, FreeRDP_ServerHostname, core->host);
    logprivacy_add_server(core->host);
    freerdp_settings_set_uint32(s, FreeRDP_ServerPort, (UINT32)core->port);
    if (core->keyboardLayout) {
        freerdp_settings_set_uint32(s, FreeRDP_KeyboardLayout, core->keyboardLayout);
    }
    if (core->user && core->user[0])     freerdp_settings_set_string(s, FreeRDP_Username, core->user);
    if (core->domain && core->domain[0]) freerdp_settings_set_string(s, FreeRDP_Domain, core->domain);
    if (core->pass && core->pass[0])     freerdp_settings_set_string(s, FreeRDP_Password, core->pass);
    freerdp_settings_set_uint32(s, FreeRDP_DesktopWidth, (UINT32)core->width);
    freerdp_settings_set_uint32(s, FreeRDP_DesktopHeight, (UINT32)core->height);
    freerdp_settings_set_uint32(s, FreeRDP_ColorDepth, 32);
    freerdp_settings_set_bool(s, FreeRDP_SoftwareGdi, TRUE);
    // Both scale factors get the device value (100/140/180) rather than the true desktop
    // percentage, because freerdp_settings_check_client_after_preconnect() in 3.27.1 reads
    // them into the synthesised monitor definition CROSSED — DeviceScaleFactor is stored as
    // the monitor's desktopScaleFactor and vice versa (libfreerdp/core/settings.c, ~1783).
    // With a Retina tab that put deviceScaleFactor=200 on the wire, and MS-RDPBCGR allows
    // only 100, 140 or 180 there. Feeding both slots a legal device value makes the packet
    // valid whichever way round they end up, and keeps working if upstream fixes the swap.
    const UINT32 scale = deviceScaleFor(core->scalePercent);
    freerdp_settings_set_uint32(s, FreeRDP_DesktopScaleFactor, scale);
    freerdp_settings_set_uint32(s, FreeRDP_DeviceScaleFactor, scale);
    freerdp_settings_set_bool(s, FreeRDP_SupportDynamicChannels, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_SupportDisplayControl, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_DynamicResolutionUpdate, TRUE);
    // GFX pipeline (essential on Win10/11 — otherwise it falls back to the slow legacy bitmap path).
    // The pipeline is wired to gdi in on_channel_connected (RDPGFX_DVC_CHANNEL_NAME).
    //
    // Escape hatch for old hosts: EGFX is the newest and least solid part of the protocol on
    // Server 2012 R2, and a session that connects, paints a little and then dies is exactly
    // what a server unhappy with it looks like. Turning it off falls back to legacy bitmap
    // updates — slower, but the code path Windows has had since 2003.
    //   defaults write ro.cremenescu.mRemoteNXT disableGfx -bool YES
    const BOOL gfx = !useLegacyGraphics &&
                     !CFPreferencesGetAppBooleanValue(CFSTR("disableGfx"),
                                                      kCFPreferencesCurrentApplication, NULL);
    WLog_INFO("com.mrng.core", "graphics pipeline %s", gfx ? "on" : "OFF (legacy bitmap path)");
    core->gfxNegotiated = gfx ? 1 : 0;
    freerdp_settings_set_bool(s, FreeRDP_SupportGraphicsPipeline, gfx);
    // THE crash fix: force single-threaded codec decoding. The startup crash
    // (EXC_BAD_ACCESS / heap corruption in progressive_decompress ->
    // winpr_SubmitThreadpoolWork, NULL work object) came from FreeRDP's
    // multi-threaded tile decoder racing on its shared thread pool when several
    // RDP sessions decode GFX concurrently — e.g. restore-sessions reconnecting
    // many saved sessions at once. DISABLE_THREADS makes every codec decode on
    // the session's own thread, killing that race at the root regardless of which
    // codec the server picks. (Disabling GfxProgressive did NOT help: older hosts
    // negotiate GFX caps < v10 which have no H264, so the server keeps sending
    // progressive surfaces no matter what — the thread pool, not the codec, was
    // the bug.) Single-threaded decode of a normal desktop is plenty fast on
    // Apple Silicon; the thread pool only matters for huge multi-monitor walls.
    freerdp_settings_set_uint32(s, FreeRDP_ThreadingFlags, THREADING_FLAGS_DISABLE_THREADS);
    // Keep the full modern codec set enabled: H264/AVC444 on hosts that negotiate
    // GFX caps >= v10, RemoteFX Progressive on the older ones (their only efficient
    // codec). Safe now that decoding is single-threaded.
    freerdp_settings_set_bool(s, FreeRDP_GfxProgressive, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_GfxH264, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_GfxAVC444v2, TRUE);
    rdpcore_set_newer_graphics(core, false);
    freerdp_settings_set_bool(s, FreeRDP_NetworkAutoDetect, TRUE);
    // Ask the server to say why it ends a session (RNS_UD_CS_SUPPORT_ERRINFO_PDU). Windows
    // sends the Set Error Info PDU only to a client that asks (MS-RDPBCGR 2.2.5.1.1); without
    // it an idle limit, a session taken over or an administrator's disconnect all read as a
    // sign-out, and thread_proc tells an intended end from a dropped network by it.
    freerdp_settings_set_bool(s, FreeRDP_SupportErrorInfoPdu, TRUE);
    // Come back by itself after a network blip, as mstsc does: up to ten tries, two seconds
    // apart (mrng_retry_dialog), each one shown over the session.
    freerdp_settings_set_bool(s, FreeRDP_AutoReconnectionEnabled, TRUE);
    freerdp_settings_set_uint32(s, FreeRDP_AutoReconnectMaxRetries, 10);
    // TCP keepalive. FreeRDP's defaults are 5s idle then 3 probes 2s apart, and on macOS
    // they really are applied per socket (tcp.c defines TCP_KEEPIDLE as TCP_KEEPALIVE on
    // Apple, so the system's 2h idle default is overridden). Eleven seconds of silence is
    // far too little for an interactive session — a tab parked on a Windows pre-logon
    // screen paints nothing at all, and aggressive probes are also the ones stateful
    // firewalls are most likely to drop, since they deliberately carry an out-of-window
    // sequence number. 60s idle + 4 probes 15s apart still catches a dead path in ~2min.
    freerdp_settings_set_uint32(s, FreeRDP_TcpKeepAliveDelay, 60);
    freerdp_settings_set_uint32(s, FreeRDP_TcpKeepAliveInterval, 15);
    freerdp_settings_set_uint32(s, FreeRDP_TcpKeepAliveRetries, 4);
    // TLS certificates are judged by the app (mrng_verify_x509), never skipped. Up to
    // 0.10.0 this set IgnoreCertificate, which let anyone on the path impersonate the
    // server and collect the NLA logon. FreeRDP's own known_hosts path is not used either:
    // with self-signed certificates reached by IP it failed inside x509_utils_from_pem.
    freerdp_settings_set_bool(s, FreeRDP_IgnoreCertificate, FALSE);
    freerdp_settings_set_bool(s, FreeRDP_ExternalCertificateManagement, TRUE);
    // Clipboard redirection (cliprdr). Enabling it makes client/common load the
    // channel; the handlers are wired in on_channel_connected.
    freerdp_settings_set_bool(s, FreeRDP_RedirectClipboard, TRUE);
    // Drive redirection: only the folder the user picked in Settings, mapped
    // read/write so files move both ways (\\tsclient\\<name> in the session).
    // No folder configured -> device redirection stays off and nothing on this Mac
    // is reachable from the remote. The folder is never created here: it must be
    // one the user already chose, so we can't silently expose an unexpected path.
    if (sharePath && sharePath[0]) {
        freerdp_settings_set_bool(s, FreeRDP_DeviceRedirection, TRUE);
        // Name the share after the folder so it's recognisable in Explorer, keeping
        // only characters that are safe in a Windows share name.
        char shareName[64] = {0};
        const char *base = strrchr(sharePath, '/');
        base = (base && base[1]) ? base + 1 : sharePath;
        size_t n = 0;
        for (size_t i = 0; base[i] && n < sizeof(shareName) - 1; i++) {
            unsigned char ch = (unsigned char)base[i];
            if (isalnum(ch) || ch == '-' || ch == '_') shareName[n++] = (char)ch;
            else if (ch == ' ' && n > 0 && shareName[n - 1] != '_') shareName[n++] = '_';
        }
        if (n == 0) snprintf(shareName, sizeof(shareName), "mRemoteNXT");
        // FreeRDP strdup's these into its device collection, so locals are fine.
        const char *driveParams[3] = { "drive", shareName, sharePath };
        freerdp_client_add_device_channel(s, 3, driveParams);
    }

    return core;
}

bool rdpcore_get_stats(RDPCore *core, RDPCoreStats *out) {
    if (!core || !out || !core->context || !core->context->rdp) return false;
    memset(out, 0, sizeof(*out));
    rdpContext *ctx = core->context;
    // Read from the main thread while the RDP thread updates them: torn values are possible
    // in principle and harmless for a display refreshed every second.
    UINT64 inPackets = 0, outPackets = 0;
    if (!freerdp_get_stats(ctx->rdp, &out->inBytes, &out->outBytes, &inPackets, &outPackets))
        return false;
    if (ctx->autodetect) {
        out->averageRTT = ctx->autodetect->netCharAverageRTT;
        out->baseRTT = ctx->autodetect->netCharBaseRTT;
        out->bandwidthKbps = ctx->autodetect->netCharBandwidth;
    }
    out->width = (int)freerdp_settings_get_uint32(ctx->settings, FreeRDP_DesktopWidth);
    out->height = (int)freerdp_settings_get_uint32(ctx->settings, FreeRDP_DesktopHeight);
    out->graphicsPipeline = core->gfxNegotiated != 0;
    out->viaGateway = freerdp_settings_get_bool(ctx->settings, FreeRDP_GatewayEnabled);
    return true;
}

void rdpcore_start(RDPCore *core) {
    if (!core || !core->context) return;
    freerdp_client_start(core->context); // -> ClientStart -> thread_proc
}

void rdpcore_stop(RDPCore *core) {
    if (!core || !core->context) return;
    freerdp_client_stop(core->context);
}

void rdpcore_free(RDPCore *core) {
    if (!core) return;
    if (core->context) {
        atomic_store(&core->stopRequested, true);
        freerdp_abort_connect_context(core->context);
        if (core->started) pthread_join(core->thread, NULL);
        freerdp_client_context_free(core->context);
        core->context = NULL;
    }
    free(core->host); free(core->user); free(core->domain); free(core->pass);
    if (core->fileCtx) cliprdr_file_context_free(core->fileCtx);
    if (core->clip) ClipboardDestroy(core->clip);
    pthread_mutex_destroy(&core->chanLock);
    free(core);
}

void rdpcore_resize(RDPCore *core, int width, int height, int scalePercent) {
    if (!core) return;
    width -= width % 2; height -= height % 2;
    core->width = width; core->height = height;
    core->scalePercent = (scalePercent >= 100 && scalePercent <= 500) ? scalePercent : 100;
    pthread_mutex_lock(&core->chanLock);
    DispClientContext *disp = core->disp;
    if (!disp || !disp->SendMonitorLayout) { pthread_mutex_unlock(&core->chanLock); return; }
    DISPLAY_CONTROL_MONITOR_LAYOUT layout;
    memset(&layout, 0, sizeof(layout));
    layout.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY;
    layout.Width = (UINT32)width;
    layout.Height = (UINT32)height;
    layout.Orientation = 0;
    // Same value in both, matching what the connect path advertises, so the server never
    // sees the scale change mid-session.
    layout.DesktopScaleFactor = deviceScaleFor(core->scalePercent);
    layout.DeviceScaleFactor = deviceScaleFor(core->scalePercent);
    disp->SendMonitorLayout(disp, 1, &layout);
    pthread_mutex_unlock(&core->chanLock);
}

// MARK: - Clipboard senders (called from the app layer)

bool rdpcore_clipboard_announce(RDPCore *core, bool hasText, bool hasImage, bool hasFiles) {
    if (!core) return false;
    pthread_mutex_lock(&core->chanLock);
    // Not until Monitor Ready: a format list sent before the handshake is a protocol
    // violation and the server may drop it. Returning false keeps the caller retrying.
    CliprdrClientContext *c = core->clipboardReady ? core->cliprdr : NULL;
    bool sent = false;
    if (c) {
        // Files only when both sides can stream them: the flags are 0 until the server
        // said so, and winpr's id is 0 when it cannot build the descriptors.
        bool offerFiles = hasFiles && core->fileFormatId
                          && (cliprdr_file_context_current_flags(core->fileCtx) & CB_STREAM_FILECLIP_ENABLED);
        CLIPRDR_FORMAT formats[3];
        memset(formats, 0, sizeof(formats));
        UINT32 n = 0;
        if (hasText)  { formats[n].formatId = CF_UNICODETEXT; n++; }
        if (hasImage) { formats[n].formatId = CF_DIB;         n++; }
        if (offerFiles) {
            // A named format: the id is whatever we registered it under, the name is what
            // the remote matches on. FreeRDP copies the string while writing the PDU.
            formats[n].formatId = core->fileFormatId;
            formats[n].formatName = (char *)"FileGroupDescriptorW";
            n++;
        }
        cliprdr_file_context_notify_new_client_format_list(core->fileCtx);
        CLIPRDR_FORMAT_LIST list = {0};
        list.numFormats = n;
        list.formats = n ? formats : NULL;
        c->ClientFormatList(c, &list);
        sent = true;
    }
    pthread_mutex_unlock(&core->chanLock);
    return sent;
}

void rdpcore_clipboard_provide(RDPCore *core, const uint8_t *data, uint32_t size) {
    if (!core) return;
    pthread_mutex_lock(&core->chanLock);
    CliprdrClientContext *c = core->cliprdr;
    if (c) {
        CLIPRDR_FORMAT_DATA_RESPONSE resp = {0};
        resp.common.msgFlags = (data && size) ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
        resp.common.dataLen = size;
        resp.requestedFormatData = (const BYTE *)data;
        c->ClientFormatDataResponse(c, &resp); // FreeRDP consumes the buffer synchronously
    }
    pthread_mutex_unlock(&core->chanLock);
}

void rdpcore_clipboard_provide_files(RDPCore *core, const char *uriList, uint32_t size) {
    if (!core) return;
    BYTE *out = NULL;
    UINT32 outSize = 0;
    pthread_mutex_lock(&core->chanLock);
    CliprdrClientContext *c = core->cliprdr;
    if (c && core->fileFormatId && uriList && size) {
        ClipboardLock(core->clip);
        // winpr reads the list, stats every entry, descends into folders, and hands back
        // FILEDESCRIPTORW records with paths relative to what was copied — exactly the
        // walk Explorer does on its side before a paste.
        UINT32 uriId = ClipboardGetFormatId(core->clip, "text/uri-list");
        if (ClipboardSetData(core->clip, uriId, uriList, size)) {
            UINT32 descSize = 0;
            FILEDESCRIPTORW *desc = ClipboardGetData(core->clip, core->fileFormatId, &descSize);
            if (desc) {
                UINT32 count = descSize / sizeof(FILEDESCRIPTORW);
                UINT32 flags = cliprdr_file_context_remote_get_flags(core->fileCtx);
                if (cliprdr_serialize_file_list_ex(flags, desc, count, &out, &outSize) != NO_ERROR) {
                    free(out); out = NULL; outSize = 0;
                } else {
                    // The helper needs the same list to serve the contents later: it
                    // walks the folders itself and matches the remote's index into the
                    // descriptor list against its own.
                    UINT32 urlSize = 0;
                    char *url = ClipboardGetData(core->clip, uriId, &urlSize);
                    if (url) { cliprdr_file_context_update_client_data(core->fileCtx, url, urlSize); free(url); }
                }
                free(desc);
            }
        }
        ClipboardUnlock(core->clip);
    }
    if (c) {
        CLIPRDR_FORMAT_DATA_RESPONSE resp = {0};
        resp.common.msgFlags = out ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
        resp.common.dataLen = outSize;
        resp.requestedFormatData = out;
        c->ClientFormatDataResponse(c, &resp);
    }
    pthread_mutex_unlock(&core->chanLock);
    free(out);
}

bool rdpcore_clipboard_request_file_contents(RDPCore *core, uint32_t streamId, uint32_t listIndex,
                                             bool sizeOnly, uint64_t offset, uint32_t length,
                                             uint32_t clipDataId) {
    if (!core) return false;
    pthread_mutex_lock(&core->chanLock);
    CliprdrClientContext *c = core->clipboardReady ? core->cliprdr : NULL;
    UINT rc = ERROR_INVALID_STATE;
    if (c) {
        CLIPRDR_FILE_CONTENTS_REQUEST req = {0};
        req.streamId = streamId;
        req.listIndex = listIndex;
        // MS-RDPECLIP 2.2.5.3: a size request carries position 0 and asks for exactly 8 bytes.
        req.dwFlags = sizeOnly ? FILECONTENTS_SIZE : FILECONTENTS_RANGE;
        req.nPositionLow = sizeOnly ? 0 : (UINT32)(offset & 0xFFFFFFFFu);
        req.nPositionHigh = sizeOnly ? 0 : (UINT32)(offset >> 32);
        req.cbRequested = sizeOnly ? 8 : length;
        // With a lock the server reads from the clipboard as it was when the files were
        // copied; without one, from whatever the clipboard holds now.
        req.haveClipDataId = clipDataId != 0;
        req.clipDataId = clipDataId;
        rc = c->ClientFileContentsRequest(c, &req);
    }
    pthread_mutex_unlock(&core->chanLock);
    return rc == CHANNEL_RC_OK;
}

void rdpcore_clipboard_unlock(RDPCore *core, uint32_t clipDataId) {
    if (!core || clipDataId == 0) return;
    pthread_mutex_lock(&core->chanLock);
    CliprdrClientContext *c = core->clipboardReady ? core->cliprdr : NULL;
    if (c) {
        CLIPRDR_UNLOCK_CLIPBOARD_DATA unlock = {0};
        unlock.clipDataId = clipDataId;
        (void)c->ClientUnlockClipboardData(c, &unlock);
    }
    pthread_mutex_unlock(&core->chanLock);
}

static rdpInput *coreInput(RDPCore *core) {
    return (core && core->context) ? core->context->input : NULL;
}

void rdpcore_mouse_move(RDPCore *core, int x, int y) {
    rdpInput *in = coreInput(core); if (!in) return;
    freerdp_input_send_mouse_event(in, PTR_FLAGS_MOVE, (UINT16)x, (UINT16)y);
}

void rdpcore_mouse_button(RDPCore *core, int button, bool down, int x, int y) {
    rdpInput *in = coreInput(core); if (!in) return;
    UINT16 flags = down ? PTR_FLAGS_DOWN : 0;
    switch (button) {
        case 1: flags |= PTR_FLAGS_BUTTON1; break;
        case 2: flags |= PTR_FLAGS_BUTTON2; break;
        case 3: flags |= PTR_FLAGS_BUTTON3; break;
        default: return;
    }
    freerdp_input_send_mouse_event(in, flags, (UINT16)x, (UINT16)y);
}

void rdpcore_scroll(RDPCore *core, int steps, int x, int y) {
    rdpInput *in = coreInput(core); if (!in) return;
    // MS-RDPBCGR TS_POINTER_EVENT: the low nine bits (WheelRotationMask) are a signed
    // two's-complement rotation, and PTR_FLAGS_WHEEL_NEGATIVE (0x0100) is that value's
    // sign bit, not a separate direction flag. One notch is 120, and nine bits hold
    // -256..255, so a fast spin goes out as several events of at most two notches each
    // (issue #18).
    int remaining = steps * 120;
    while (remaining != 0) {
        int chunk = remaining > 240 ? 240 : (remaining < -240 ? -240 : remaining);
        UINT16 flags = PTR_FLAGS_WHEEL | (UINT16)(chunk & WheelRotationMask);
        freerdp_input_send_mouse_event(in, flags, (UINT16)x, (UINT16)y);
        remaining -= chunk;
    }
}

void rdpcore_set_keyboard_layout(RDPCore *core, uint32_t klid) {
    if (!core) return;
    core->keyboardLayout = klid;
    // Into the settings directly. rdpcore_create has already run by the time this can be
    // called, so the copy it makes of the field always saw 0 and the layout never left.
    if (core->context && klid)
        freerdp_settings_set_uint32(core->context->settings, FreeRDP_KeyboardLayout, klid);
}

void rdpcore_set_newer_graphics(RDPCore *core, bool on) {
    if (!core || !core->context) return;
    // FreeRDP 3.27.1, in release 0.10.0, offered versions 8 and 8.1 of the pipeline; since
    // 3.34.0 (its commit 86364ef60) it offers 10 to 10.7 as well, and Windows picks one of those.
    //
    // The filter has one bit for each version to leave out, in the order of the library's own
    // list. That order depends on how the library was built, so the test
    // testTheServerIsOfferedTheTwoOldestGraphicsVersions reads what really goes out.
    const UINT32 twoOldest = 0x3;
    freerdp_settings_set_uint32(core->context->settings, FreeRDP_GfxCapsFilter, on ? 0 : ~twoOldest);
}

void rdpcore_set_sound(RDPCore *core, int mode) {
    if (!core || !core->context) return;
    rdpSettings *s = core->context->settings;
    if (mode == RDPCORE_SOUND_LOCAL) {
        // The static and the dynamic rdpsnd channel both, since the server picks one, each
        // told to use the AudioQueue backend in RDPSound.c. Added here, before connecting,
        // they are the ones FreeRDP keeps when it adds its own channels at connect time.
        const char *const params[] = { RDPSND_CHANNEL_NAME, "sys:" RDPSOUND_SUBSYSTEM };
        freerdp_settings_set_bool(s, FreeRDP_AudioPlayback, TRUE);
        freerdp_settings_set_bool(s, FreeRDP_RemoteConsoleAudio, FALSE);
        if (!freerdp_client_add_static_channel(s, ARRAYSIZE(params), params) ||
            !freerdp_client_add_dynamic_channel(s, ARRAYSIZE(params), params))
            WLog_ERR("com.cremenescu.mrng.sound", "could not add the sound channels");
    } else {
        freerdp_settings_set_bool(s, FreeRDP_AudioPlayback, FALSE);
        freerdp_settings_set_bool(s, FreeRDP_RemoteConsoleAudio, mode == RDPCORE_SOUND_REMOTE);
    }
}

void rdpcore_set_gateway(RDPCore *core, const char *host, int port, int usage, bool sameCredentials,
                         const char *user, const char *domain, const char *pass) {
    if (!core || !core->context || !host || !host[0]) return;
    rdpSettings *s = core->context->settings;
    // Enables the gateway; DETECT also sets GatewayBypassLocal.
    freerdp_set_gateway_usage_method(s, usage == 2 ? TSC_PROXY_MODE_DETECT : TSC_PROXY_MODE_DIRECT);
    freerdp_settings_set_string(s, FreeRDP_GatewayHostname, host);
    logprivacy_add_server(host);
    freerdp_settings_set_uint32(s, FreeRDP_GatewayPort, port > 0 ? (UINT32)port : 443);
    // HTTPS first — what every current Windows gateway speaks — with RPC over HTTP as the
    // fallback for old ones.
    freerdp_settings_set_bool(s, FreeRDP_GatewayHttpTransport, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_GatewayRpcTransport, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_GatewayUseSameCredentials, sameCredentials ? TRUE : FALSE);
    if (user && user[0]) freerdp_settings_set_string(s, FreeRDP_GatewayUsername, user);
    if (domain && domain[0]) freerdp_settings_set_string(s, FreeRDP_GatewayDomain, domain);
    if (pass && pass[0]) freerdp_settings_set_string(s, FreeRDP_GatewayPassword, pass);
    WLog_INFO("com.mrng.core", "RD Gateway %s:%d (%s)", host, port > 0 ? port : 443,
              usage == 2 ? "detect" : "always");
}

void rdpcore_key_unicode(RDPCore *core, uint16_t unicode, bool down) {
    rdpInput *in = coreInput(core); if (!in) return;
    UINT16 flags = down ? 0 : KBD_FLAGS_RELEASE;
    freerdp_input_send_unicode_keyboard_event(in, flags, unicode);
}

void rdpcore_key_scancode(RDPCore *core, uint8_t code, bool extended, bool down) {
    rdpInput *in = coreInput(core); if (!in) return;
    UINT16 flags = down ? KBD_FLAGS_DOWN : KBD_FLAGS_RELEASE;
    if (extended) flags |= KBD_FLAGS_EXTENDED;
    freerdp_input_send_keyboard_event(in, flags, code);
}

void rdpcore_key_pause(RDPCore *core) {
    rdpInput *in = coreInput(core); if (!in) return;
    freerdp_input_send_keyboard_pause_event(in);
}

uint16_t rdpcore_scancode_for_mac_keycode(uint16_t keycode) {
    // WinPR takes the Mac keycode as it is, with no offset, and marks E0 with KBDEXT.
    DWORD vk = GetVirtualKeyCodeFromKeycode(keycode, WINPR_KEYCODE_TYPE_APPLE);
    if (vk == 0) return 0;
    DWORD sc = GetVirtualScanCodeFromVirtualKeyCode(vk, WINPR_KBD_TYPE_IBM_ENHANCED);
    if ((sc & 0xFF) == 0) return 0;
    return (uint16_t)(sc & (0xFF | KBDEXT));
}

void rdpcore_key_special(RDPCore *core, int key, bool down) {
    rdpInput *in = coreInput(core); if (!in) return;
    UINT8 code = 0; BOOL ext = FALSE;
    switch (key) {
        case RDPCORE_KEY_ENTER:     code = 0x1C; break;
        case RDPCORE_KEY_BACKSPACE: code = 0x0E; break;
        case RDPCORE_KEY_TAB:       code = 0x0F; break;
        case RDPCORE_KEY_ESCAPE:    code = 0x01; break;
        case RDPCORE_KEY_SPACE:     code = 0x39; break;
        case RDPCORE_KEY_UP:        code = 0x48; ext = TRUE; break;
        case RDPCORE_KEY_DOWN:      code = 0x50; ext = TRUE; break;
        case RDPCORE_KEY_LEFT:      code = 0x4B; ext = TRUE; break;
        case RDPCORE_KEY_RIGHT:     code = 0x4D; ext = TRUE; break;
        case RDPCORE_KEY_DELETE:    code = 0x53; ext = TRUE; break;
        case RDPCORE_KEY_SHIFT:     code = 0x2A; break;
        case RDPCORE_KEY_CONTROL:   code = 0x1D; break;
        case RDPCORE_KEY_ALT:       code = 0x38; break;
        case RDPCORE_KEY_COMMAND:   code = 0x5B; ext = TRUE; break;
        default: return;
    }
    UINT16 flags = down ? KBD_FLAGS_DOWN : KBD_FLAGS_RELEASE;
    if (ext) flags |= KBD_FLAGS_EXTENDED;
    freerdp_input_send_keyboard_event(in, flags, code);
}
