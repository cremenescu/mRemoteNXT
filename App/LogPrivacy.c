/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#include "LogPrivacy.h"

#include <arpa/inet.h>
#include <ctype.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define COUNT_OF(array) (sizeof(array) / sizeof *(array))

typedef enum {
    LOG_NOTHING,                        // not private: it stays
    LOG_ACCOUNT,
    LOG_SERVER,
    LOG_DESKTOP_NAME,                   // what a VNC server calls itself
    LOG_PRIVATE_IPV4,
    LOG_PUBLIC_IPV4,
    LOG_PRIVATE_IPV6,
    LOG_PUBLIC_IPV6,
    LOG_FILE,
    LOG_FOLDER,
    LOG_HOME,
    LOG_SOUND_OUTPUT,
    LOG_KINDS
} LogKind;

// Something to leave out of a message, from start to end. `from` is where it counts from when
// two of them are in each other's way: the words it is known by, if those are in front of it.
typedef struct {
    const char *from, *start, *end;
    LogKind kind;
} LogValue;

// The messages come from the threads of every session, the settings and the names from the
// main one.
static pthread_mutex_t logPrivacyLock = PTHREAD_MUTEX_INITIALIZER;
static struct { bool servers, files; } logHides[LOGPRIVACY_LOGS] = {
    [LOGPRIVACY_RDP] = { true, true },
    [LOGPRIVACY_VNC] = { true, true },
};

// MARK: - Which values are private

// The account and the cookies of a session, hidden whatever the settings say. A row is the text
// in front of such a value, upper or lower case alike, and the text behind it (NULL: the value
// runs to the end). RDPSessionTests looks for them in the log of real sessions, so an update of
// the library that words one differently is noticed; the old form (V1) and the gateway's are
// only in LogPrivacyTests.
static const struct { const char *before, *after; } logAlways[] = {
    // The cookie a dropped session is picked up again with, no password needed. First the
    // server's, then the client's answer to it: FreeRDP 3.34 has the two names the wrong way round.
    { "SecurityVerifier: ", NULL },
    { "ArcRandomBits: ", NULL },
    // Who was logged on, and the same again as DOMAIN\user [session].
    { "UserName: [", "] Domain: [" },
    { "] Domain: [", "]" },
    { "Logon Info V1 [", " [" },
    { "Logon Info V2 [", " [" },
    // The account to use on the server a session is redirected to.
    { "Username: ", " invalid" },
    { "Domain: ", " invalid" },
    // From the headers of an RD Gateway's answer: its cookies, where it sends the client to sign
    // in, the domain it asks for, and its side of the sign-in, which has the domain in base64.
    { "Set-Cookie: ", NULL },
    { "] Location: ", NULL },
    { "realm=\"", "\"" },
    { "WWW-Authenticate: NTLM ", NULL },
    { "WWW-Authenticate: Negotiate ", NULL },
};
// The cookies are written as numbers, so these rows count in a message without text as well.
enum { LOG_ALWAYS_AS_NUMBERS = 2 };

// The messages with a name in them, word for word, and what each value in them is: s a server,
// n what a server calls itself, f a file, d a folder, o a sound output, a the account, - nothing
// to hide. They are FreeRDP's as of 3.34.1, but for LibVNCClient's and the app's own at the end.
// LogPrivacyTests looks for each one in the libraries, so an update that words one differently is
// noticed.
static const struct { const char *format, *values; } logMessages[] = {
    // Where a session goes.
    { "resolved %s: try to connect to %s", "ss" },
    { "getaddrinfo(%s) failed with %s", "s-" },
    { "connect to %s:%s failed with error: %s [%d]", "s---" },
    { "connecting to %s %d", "s-" },
    { "ConnectLayer %s:%d [%ums] failed", "s--" },
    { "failed to generate SHA1 of hostname '%s'", "s" },
    // Where a server sends it on to.
    { "TargetNetAddress %s", "s" },
    { "TargetNetAddress %s invalid", "s" },
    { "TargetNetAddresses[%u]: %s", "-s" },
    { "TargetNetAddresses[%u]: %s invalid", "-s" },
    { "TargetFQDN: %s", "s" },
    { "TargetFQDN: %s invalid", "s" },
    { "TargetNetBiosName: %s", "s" },
    { "TargetNetBiosName: %s invalid", "s" },
    { "[redirection] Expected TsvUrl '%s' [%zu], but got '%s' [%zu]", "s-s-" },
    { "the redirection used a one-time RDSTLS token, reconnecting through %s", "s" },
    // Through a proxy, if the environment names one.
    { "Parsed proxy configuration: %s://%s:%s@%s:%hu", "-a-s-" },
    { "Parsed proxy configuration: %s://%s:%hu", "-s-" },
    { "Failed to parse proxy configuration: %s://%s:%hu", "-a-" },
    { "%s => %s (%zu)", "ss-" },
    { "deactivating proxy: %s [%s=%s]", "s-s" },
    { "Successfully connected to %s:%hu", "s-" },
    { "HTTP Reply headers too long: %s", "a" },
    // The files copied to the server, and those it reads and writes in the shared folder.
    { "closing file %s after read", "f" },
    { "closing file %s after error %u", "f-" },
    { "closing file %s, discarding entry", "f" },
    { "file [%zu] %s: %lld", "-f-" },
    { "[lockID %u, index %u] failed to open file '%s' [size %lld] %s [%d]", "--f---" },
    { "URI format are not supported: %s", "f" },
    { "invalid file name component: %s", "f" },
    { "failed to open file %s: 0x%08x", "f-" },
    { "failed to open file %s", "f" },
    { "Get file [%s] information fail: 0x%08x", "f-" },
    { "%s %s failed with %s [0x%08x]", "-f--" },
    { "File %s already locked!", "f" },
    { "File %s is not locked!", "f" },
    { "Unable to set file time %s (%u)", "f-" },
    { "Unable to set file time for %s", "f" },
    { "Unable to set file attributes for %s", "f" },
    { "Unable to truncate %s to %lld (%u)", "f--" },
    { "[rdpdr] received invalid file path '%s' from server, aborting!", "f" },
    // The shared folder itself.
    { "Loading device service %s [%s] (static)", "-d" },
    { "registered [%9s] device #%u: %5s (type=%2u id=%2u)", "--d--" },
    { "Invalid drive to redirect: '%s' does not exist, skipping.", "d" },
    // LibVNCClient's. A server's name for itself can have its address in it (UltraVNC) or an
    // account (TigerVNC). The chat is what someone typed, so it is never written.
    { "Desktop name \"%s\"", "n" },
    { "Received TextChat \"%s\"", "a" },
    // The app's own (RDPCore.c, RDPSound.c).
    { "RD Gateway %s:%d (%s)", "s--" },
    { "sound started: %u Hz, %u channel(s), on %s", "--o" },
    { "the sound follows the default output to %s", "o" },
};
enum { LOG_VALUES_MAX = 6 };            // the most a message above has

// MARK: - Labels

// The names written so far, each with its number. Servers the sessions go to are here from the
// start and get a number when they first come up.
typedef struct {
    char *text;
    size_t length;
    unsigned number;
    bool sought;                        // a server to look for in every message
} LogName;

enum { LOG_NAMES_MAX = 1000 };          // of a kind; any more go without a number
static struct {
    LogName *names;
    size_t count;
    unsigned numbered;
} logNames[LOG_KINDS];

// The entry of a name, made if it is new. NULL when there is no more room.
static LogName *log_name(LogKind kind, const char *start, const char *end) {
    const size_t length = (size_t)(end - start);
    for (size_t i = 0; i < logNames[kind].count; i++) {
        LogName *name = &logNames[kind].names[i];
        if (name->length == length && strncasecmp(name->text, start, length) == 0) return name;
    }
    if (logNames[kind].count == LOG_NAMES_MAX) return NULL;
    if (!logNames[kind].names) logNames[kind].names = calloc(LOG_NAMES_MAX, sizeof(LogName));
    char *text = logNames[kind].names ? strndup(start, length) : NULL;
    if (!text) return NULL;
    LogName *name = &logNames[kind].names[logNames[kind].count++];
    *name = (LogName){ .text = text, .length = length };
    return name;
}

static int log_write_label(FILE *out, const LogValue *value) {
    static const char *const labels[LOG_KINDS] = {
        [LOG_SERVER] = "server",
        [LOG_PRIVATE_IPV4] = "private IPv4",
        [LOG_PUBLIC_IPV4] = "public IPv4",
        [LOG_PRIVATE_IPV6] = "private IPv6",
        [LOG_PUBLIC_IPV6] = "public IPv6",
        [LOG_FILE] = "file",
        [LOG_FOLDER] = "folder",
        [LOG_SOUND_OUTPUT] = "sound output",
    };
    if (value->kind == LOG_ACCOUNT) return fprintf(out, "<hidden>");
    if (value->kind == LOG_HOME) return fprintf(out, "~");
    const LogKind kind = value->kind == LOG_DESKTOP_NAME ? LOG_SERVER : value->kind;
    LogName *name = log_name(kind, value->start, value->end);
    if (!name) return fprintf(out, "<%s>", labels[kind]);
    if (!name->number) name->number = ++logNames[kind].numbered;
    // What a server calls itself may be any word, "VNC" or "desktop": other messages keep it.
    if (value->kind == LOG_SERVER) name->sought = true;
    return fprintf(out, "<%s %u>", labels[kind], name->number);
}

// MARK: - Finding them

// Keeps whichever comes first in the message, the earlier of the two if they start together.
static void log_first(LogValue *first, LogValue other) {
    if (!first->from || other.from < first->from) *first = other;
}

// Letters, digits and what else a computer's name may have in it, but for the dots.
static bool log_is_name(char c) {
    return isalnum((unsigned char)c) || c == '-' || c == '_' || (c & 0x80);
}

// What the name or address of a server is. This Mac itself is nothing to hide.
static LogKind log_server_kind(const char *start, const char *end) {
    const size_t length = (size_t)(end - start);
    if (length == 9 && strncasecmp(start, "localhost", length) == 0) return LOG_NOTHING;
    char text[INET6_ADDRSTRLEN];
    if (length >= sizeof text) return LOG_SERVER;
    memcpy(text, start, length);
    text[length] = '\0';
    struct in_addr v4;
    if (inet_pton(AF_INET, text, &v4) == 1) {
        const uint32_t a = ntohl(v4.s_addr);
        if (a == INADDR_ANY || a >> 24 == 127) return LOG_NOTHING;
        // 10/8, 172.16/12, 192.168/16, a provider's own 100.64/10, and 169.254/16 without DHCP.
        return a >> 24 == 10 || a >> 20 == 0xac1 || a >> 16 == 0xc0a8 || a >> 22 == 0x191 || a >> 16 == 0xa9fe
            ? LOG_PRIVATE_IPV4 : LOG_PUBLIC_IPV4;
    }
    struct in6_addr v6;
    if (inet_pton(AF_INET6, text, &v6) == 1) {
        if (IN6_IS_ADDR_UNSPECIFIED(&v6) || IN6_IS_ADDR_LOOPBACK(&v6)) return LOG_NOTHING;
        return (v6.s6_addr[0] & 0xfe) == 0xfc || IN6_IS_ADDR_LINKLOCAL(&v6) ? LOG_PRIVATE_IPV6 : LOG_PUBLIC_IPV6;
    }
    return LOG_SERVER;
}

// Finds what each conversion of a printf format became in the text made from it. A value to
// hide takes as much of the text as it can and any other as little: a name may have the very
// words in it that follow it in the message.
static bool log_match(const char *format, const char *text, const char *kinds, LogValue *values) {
    while (*format && *format != '%') {
        if (*format++ != *text++) return false;
    }
    if (!*format) return !*text;
    const char *rest = format + 1 + strcspn(format + 1, "dsux") + 1;
    const bool hidden = *kinds != '-';
    const size_t length = strlen(text);
    for (size_t i = 0; i <= length; i++) {
        const char *end = text + (hidden ? length - i : i);
        if (!log_match(rest, end, kinds + 1, values + 1)) continue;
        *values = (LogValue){ .from = text, .start = text, .end = end };
        return true;
    }
    return false;
}

// Whether a format is the listed one, but for the newline LibVNCClient has at the end of its own.
static bool log_is_format(const char *format, const char *listed) {
    while (*listed && *format == *listed) {
        format++;
        listed++;
    }
    return !*listed && (!*format || strcmp(format, "\n") == 0);
}

// The private values of one of the messages listed above. Returns how many.
static int log_listed(const char *text, const char *format, bool servers, bool files, LogValue *out) {
    size_t i = 0;
    while (i < COUNT_OF(logMessages) && !log_is_format(format, logMessages[i].format)) i++;
    LogValue values[LOG_VALUES_MAX];
    if (i == COUNT_OF(logMessages) ||
        !log_match(logMessages[i].format, text, logMessages[i].values, values)) return 0;
    int count = 0;
    for (int v = 0; logMessages[i].values[v]; v++) {
        LogValue value = values[v];
        while (value.start < value.end && *value.start == ' ') value.start++;   // "%5s"
        if (value.start == value.end) continue;
        switch (logMessages[i].values[v]) {
            case 'a': value.kind = LOG_ACCOUNT; break;
            case 's':
            case 'n':
                value.kind = servers ? log_server_kind(value.start, value.end) : LOG_NOTHING;
                if (value.kind == LOG_SERVER && logMessages[i].values[v] == 'n') value.kind = LOG_DESKTOP_NAME;
                break;
            case 'f': value.kind = files ? LOG_FILE : LOG_NOTHING; break;
            case 'd': value.kind = files ? LOG_FOLDER : LOG_NOTHING; break;
            case 'o': value.kind = files ? LOG_SOUND_OUTPUT : LOG_NOTHING; break;
            default:  value.kind = LOG_NOTHING;
        }
        if (value.kind != LOG_NOTHING) out[count++] = value;
    }
    return count;
}

static void log_next_account(const char *p, bool words, LogValue *first) {
    const size_t rows = words ? COUNT_OF(logAlways) : LOG_ALWAYS_AS_NUMBERS;
    for (size_t i = 0; i < rows; i++) {
        const char *before = strcasestr(p, logAlways[i].before), *after = logAlways[i].after;
        if (!before) continue;
        const char *start = before + strlen(logAlways[i].before), *end = start + strlen(start);
        // Up to the last one there is: the value itself may hold the same characters.
        for (const char *q = start; after && (q = strstr(q, after)); q++) end = q;
        log_first(first, (LogValue){ before, start, end, LOG_ACCOUNT });
    }
}

// The home folder, whose name is the user's, wherever a path in it comes up.
static void log_next_home(const char *p, LogValue *first) {
    const char *home = getenv("HOME");
    const size_t length = home ? strlen(home) : 0;
    if (length < 2) return;
    for (const char *h = p; (h = strcasestr(h, home)); h += length) {
        const char *end = h + length;
        // Not /Users/me2 or /Users/me.old for /Users/me.
        if (log_is_name(*end) || (*end == '.' && log_is_name(end[1]))) continue;
        log_first(first, (LogValue){ h, h, end, LOG_HOME });
        return;
    }
}

// The address in a run of two or more hex digits, dots and colons: all of it, or what is left
// without the end of a sentence, a port behind it or a number in front ("3:10.0.0.1"). False if
// there is none, or one that is nothing to hide.
static bool log_address(const char *start, const char *end, LogValue *address) {
    if (end[-1] == '.' || (end[-1] == ':' && end[-2] != ':')) end--;
    const char *firstColon = NULL, *lastColon = NULL;
    for (const char *c = start; c < end; c++) {
        if (*c != ':') continue;
        if (!firstColon) firstColon = c;
        lastColon = c;
    }
    for (int i = 0; i < 4; i++) {
        if (i > 0 && !firstColon) return false;
        const char *from = i & 2 ? firstColon + 1 : start, *to = i & 1 ? lastColon : end;
        const LogKind kind = from < to ? log_server_kind(from, to) : LOG_SERVER;
        if (kind == LOG_SERVER) continue;
        *address = (LogValue){ from, from, to, kind };
        return kind != LOG_NOTHING;
    }
    return false;
}

static void log_next_address(const char *p, LogValue *first) {
    while (*p) {
        const char *start = p;
        int dots = 0, colons = 0;
        bool hex = true;
        for (; isalnum((unsigned char)*p) || *p == '_' || (*p & 0x80) || *p == '.' || *p == ':'; p++) {
            if (*p == '.') dots++;
            else if (*p == ':') colons++;
            else if (!isxdigit((unsigned char)*p)) hex = false;
            // What is behind the colon after a word is looked at by itself.
            if (*p == ':' && !hex) break;
        }
        LogValue address;
        if (hex && (dots >= 3 || colons >= 2) && log_address(start, p, &address)) {
            log_first(first, address);
            return;
        }
        if (*p) p++;
    }
}

// The name of a server a session goes to, or of one that a message has named, as a word of its
// own. With dots it is hidden whole: after "srv", "srv.example.com" as well.
static void log_next_server(const char *text, const char *p, LogValue *first) {
    if (!logNames[LOG_SERVER].count) return;
    for (const char *c = p; *c; c++) {
        if (!log_is_name(*c) || (c > text && log_is_name(c[-1]))) continue;
        size_t length = 1;              // a single letter is no name to look for
        for (size_t i = 0; i < logNames[LOG_SERVER].count; i++) {
            const LogName *name = &logNames[LOG_SERVER].names[i];
            if (name->sought && name->length > length && strncasecmp(c, name->text, name->length) == 0 &&
                !log_is_name(c[name->length])) length = name->length;
        }
        if (length == 1) continue;
        const char *start = c, *end = c + length;
        while (end[0] == '.' && log_is_name(end[1])) {
            for (end++; log_is_name(*end); end++) continue;
        }
        while (start - p >= 2 && start[-1] == '.' && log_is_name(start[-2])) {
            for (start--; start > p && log_is_name(start[-1]); start--) continue;
        }
        log_first(first, (LogValue){ start, start, end, LOG_SERVER });
        return;
    }
}

// Whether a format puts text into its message. The many that only have numbers are spared most
// of the searching.
static bool log_has_text(const char *format) {
    if (!format) return true;
    for (const char *p = format; (p = strchr(p, '%')); ) {
        p += 1 + strspn(p + 1, "-+ #0123456789.*hlqjztL");
        if (*p == 's' || *p == 'S') return true;
        if (*p) p++;
    }
    return false;
}

// MARK: - Interface

void logprivacy_set_hidden(LogPrivacyLog log, bool servers, bool files) {
    pthread_mutex_lock(&logPrivacyLock);
    logHides[log].servers = servers;
    logHides[log].files = files;
    pthread_mutex_unlock(&logPrivacyLock);
}

void logprivacy_add_server(const char *name) {
    if (!name || !name[0]) return;
    const char *end = name + strlen(name);
    if (log_server_kind(name, end) != LOG_SERVER) return;
    pthread_mutex_lock(&logPrivacyLock);
    LogName *server = log_name(LOG_SERVER, name, end);
    if (server) server->sought = true;
    pthread_mutex_unlock(&logPrivacyLock);
}

int logprivacy_write(LogPrivacyLog log, FILE *out, const char *text, const char *format) {
    pthread_mutex_lock(&logPrivacyLock);
    const bool servers = logHides[log].servers, files = logHides[log].files;
    const bool words = log_has_text(format);
    LogValue listed[LOG_VALUES_MAX];
    const int count = words && format ? log_listed(text, format, servers, files, listed) : 0;
    int written = 0;
    const char *p = text;
    for (;;) {
        LogValue first = { .from = NULL };
        log_next_account(p, words, &first);
        for (int i = 0; i < count; i++) {
            if (listed[i].from >= p) log_first(&first, listed[i]);
        }
        if (files && words) log_next_home(p, &first);
        if (servers) {
            log_next_address(p, &first);
            if (words) log_next_server(text, p, &first);
        }
        if (!first.from) break;
        written += fprintf(out, "%.*s", (int)(first.start - p), p);
        written += log_write_label(out, &first);
        p = first.end;
    }
    pthread_mutex_unlock(&logPrivacyLock);
    return written + fprintf(out, "%s", p);
}
