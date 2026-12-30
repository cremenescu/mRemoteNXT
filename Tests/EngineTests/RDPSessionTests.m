/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// The RDP engine (App/RDP/RDPCore.c) in real sessions, against RDPTestServer: an RDP server
// in this process, on FreeRDP's own server library, speaking TLS on 127.0.0.1. What the app
// is told (size, pictures, pointer, reconnects, why it ended) and what the server receives
// (the logon, mouse and keyboard as Windows decodes them).

#import <XCTest/XCTest.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <unistd.h>

#include "RDPCore.h"
#include "RDPProbe.h"
#include "RDPTestServer.h"

// MS-RDPBCGR values the tests spell out.
enum {
    kErrorInfoByAdmin = 0x01, kErrorInfoIdleTimeout = 0x03, kErrorInfoTakenOver = 0x05,
    kErrorInfoLogoff = 0x0C,
    // Windows sends them when it shuts down or restarts; FreeRDP names them from 3.35.0 on.
    kErrorInfoServerShutdown = 0x19, kErrorInfoServerReboot = 0x1A,
    kKeyExtended = 0x0100, kKeyRelease = 0x8000,
    kSupportsErrorInfo = 0x0001,   // RNS_UD_CS_SUPPORT_ERRINFO_PDU, client core data
};

// MARK: - What the app is told

/// The engine's callbacks, collected. Every field is read and written with `lock` held.
@interface RDPSession : NSObject {
@public
    NSLock *lock;
    int connected;
    int width, height;                       // of the latest onConnected
    NSData *image;                           // the latest picture, B G R A
    int imageWidth, imageHeight, imageStride;
    NSMutableArray<NSString *> *pointer;     // "shape 32x32 at 3,5", "hidden", "default"
    NSData *pointerPixels;                   // of the latest shape, B G R A
    NSMutableArray<NSNumber *> *reconnecting;
    int legacySuggested;
    int ended;
    NSString *error;
    NSString *reasonKey;
    int certificatesAsked;                   // onVerifyCertificate calls
    BOOL refuseCertificate;                  // what onVerifyCertificate answers
    NSMutableArray<NSString *> *withoutTLS;  // onServerWithoutTLS calls, "127.0.0.1:3389"
    BOOL refuseWithoutTLS;                   // what onServerWithoutTLS answers
    dispatch_semaphore_t holdWithoutTLS;     // when set, it answers only once this is signalled
}
@end

@implementation RDPSession
- (instancetype)init {
    if ((self = [super init])) {
        lock = [NSLock new];
        pointer = [NSMutableArray array];
        reconnecting = [NSMutableArray array];
        withoutTLS = [NSMutableArray array];
    }
    return self;
}
@end

static void s_connected(void *ctx, int width, int height) {
    RDPSession *e = (__bridge RDPSession *)ctx;
    [e->lock lock];
    e->connected++;
    e->width = width;
    e->height = height;
    [e->lock unlock];
}

static void s_image(void *ctx, const uint8_t *bgra, int width, int height, int stride) {
    @autoreleasepool {
        RDPSession *e = (__bridge RDPSession *)ctx;
        NSData *copy = [NSData dataWithBytes:bgra length:(NSUInteger)stride * (NSUInteger)height];
        [e->lock lock];
        e->image = copy;
        e->imageWidth = width;
        e->imageHeight = height;
        e->imageStride = stride;
        [e->lock unlock];
    }
}

static void s_disconnected(void *ctx, const char *error, const char *reasonKey) {
    @autoreleasepool {
        RDPSession *e = (__bridge RDPSession *)ctx;
        NSString *err = error ? ([NSString stringWithUTF8String:error] ?: @"<not UTF-8>") : nil;
        NSString *reason = reasonKey ? @(reasonKey) : nil;
        [e->lock lock];
        e->ended++;
        e->error = err;
        e->reasonKey = reason;
        [e->lock unlock];
    }
}

// The test server's certificate is self-signed: the app would ask, the tests answer.
static bool s_verify_certificate(void *ctx, const char *pem, const char *host, uint16_t port,
                                 uint32_t flags) {
    (void)host; (void)port; (void)flags;
    RDPSession *e = (__bridge RDPSession *)ctx;
    [e->lock lock];
    e->certificatesAsked++;
    BOOL refuse = e->refuseCertificate;
    [e->lock unlock];
    return pem && strstr(pem, "BEGIN CERTIFICATE") && !refuse;
}

static bool s_server_without_tls(void *ctx, const char *host, uint16_t port) {
    @autoreleasepool {
        RDPSession *e = (__bridge RDPSession *)ctx;
        [e->lock lock];
        [e->withoutTLS addObject:[NSString stringWithFormat:@"%s:%u", host, port]];
        dispatch_semaphore_t hold = e->holdWithoutTLS;
        [e->lock unlock];
        if (hold) dispatch_semaphore_wait(hold, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        [e->lock lock];
        BOOL refuse = e->refuseWithoutTLS;
        [e->lock unlock];
        return !refuse;
    }
}

static void s_reconnecting(void *ctx, int attempt) {
    RDPSession *e = (__bridge RDPSession *)ctx;
    [e->lock lock];
    [e->reconnecting addObject:@(attempt)];
    [e->lock unlock];
}

static void s_legacy(void *ctx) {
    RDPSession *e = (__bridge RDPSession *)ctx;
    [e->lock lock];
    e->legacySuggested++;
    [e->lock unlock];
}

static void s_pointer_shape(void *ctx, const uint8_t *bgra, int width, int height, int hotX, int hotY) {
    @autoreleasepool {
        RDPSession *e = (__bridge RDPSession *)ctx;
        NSData *copy = [NSData dataWithBytes:bgra length:(NSUInteger)width * (NSUInteger)height * 4];
        NSString *line = [NSString stringWithFormat:@"shape %dx%d at %d,%d", width, height, hotX, hotY];
        [e->lock lock];
        e->pointerPixels = copy;
        [e->pointer addObject:line];
        [e->lock unlock];
    }
}

static void s_pointer_hidden(void *ctx) {
    RDPSession *e = (__bridge RDPSession *)ctx;
    [e->lock lock];
    [e->pointer addObject:@"hidden"];
    [e->lock unlock];
}

static void s_pointer_default(void *ctx) {
    RDPSession *e = (__bridge RDPSession *)ctx;
    [e->lock lock];
    [e->pointer addObject:@"default"];
    [e->lock unlock];
}

typedef struct {
    const char *host;
    int port;
    const char *user, *domain, *password;
    int width, height, scale;
    int legacyGraphics;
    BOOL nobodyToAsk;   // no onServerWithoutTLS
} SessionArgs;

/// A port on 127.0.0.1 that nothing listens on: the system hands one out, and it is let go.
static int closed_port(void) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET };
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof a;
    int port = -1;
    if (s >= 0 && bind(s, (struct sockaddr *)&a, sizeof a) == 0 &&
        getsockname(s, (struct sockaddr *)&a, &len) == 0)
        port = ntohs(a.sin_port);
    if (s >= 0) close(s);
    return port;
}

/// What the server received, one line per event: "mouse 0x0800 100,200", "key 0x1C down ext",
/// "unicode 0x0103 up". Of the keyboard flags only release and extended are kept: they are
/// all a fast-path keyboard event carries.
static NSArray<NSString *> *render_input(const RDPTestInput *events, int count) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        const RDPTestInput *e = &events[i];
        const char *direction = (e->flags & kKeyRelease) ? "up" : "down";
        switch (e->kind) {
        case RDPTEST_MOUSE:
            [lines addObject:[NSString stringWithFormat:@"mouse 0x%04X %u,%u", e->flags, e->x, e->y]];
            break;
        case RDPTEST_KEY:
            [lines addObject:[NSString stringWithFormat:@"key 0x%02X %s%s", e->code, direction,
                                                        (e->flags & kKeyExtended) ? " ext" : ""]];
            break;
        case RDPTEST_UNICODE:
            [lines addObject:[NSString stringWithFormat:@"unicode 0x%04X %s", e->code, direction]];
            break;
        }
    }
    return lines;
}

/// width x height pixels, every one different, alpha included.
static NSData *pattern(int width, int height, uint8_t seed) {
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)width * (NSUInteger)height * 4];
    uint8_t *p = d.mutableBytes;
    for (int y = 0; y < height; y++)
        for (int x = 0; x < width; x++) {
            uint8_t *px = p + ((size_t)y * width + x) * 4;
            px[0] = (uint8_t)(seed + x * 7);           // B
            px[1] = (uint8_t)(seed + y * 11);          // G
            px[2] = (uint8_t)(seed ^ (x * 3 + y * 5)); // R
            px[3] = (uint8_t)(0x20 + ((x + y) * 9) % 0xE0);   // A
        }
    return d;
}

/// A server written out by hand, for what must not reach one. It answers the first packet of
/// every connection with `answer` and keeps whatever comes after that packet.
@interface HandServer : NSObject {
    NSData *_answer;
    double _hangUpAfter;        // seconds after its answer, 0 = it leaves that to the client
    NSLock *_lock;              // for the three below
    NSMutableData *_received;
    int _connections;
    BOOL _finished;
    atomic_bool _closing;
}
@property (readonly) int port;
@end

@implementation HandServer

- (instancetype)initWithAnswer:(NSData *)answer hangUpAfter:(double)seconds {
    if ((self = [super init])) {
        _answer = answer;
        _hangUpAfter = seconds;
        _lock = [NSLock new];
        _received = [NSMutableData data];
        int listener = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET };
        a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        socklen_t len = sizeof a;
        if (listener < 0 || bind(listener, (struct sockaddr *)&a, sizeof a) != 0 || listen(listener, 8) != 0 ||
            getsockname(listener, (struct sockaddr *)&a, &len) != 0) {
            if (listener >= 0) close(listener);
            return nil;
        }
        _port = ntohs(a.sin_port);
        [NSThread detachNewThreadWithBlock:^{ [self serve:listener]; }];
    }
    return self;
}

- (void)serve:(int)listener {
    enum { kMost = 32 };
    struct pollfd fds[kMost] = { { .fd = listener, .events = POLLIN } };
    NSMutableData *first[kMost] = { nil };   // the packet being read; nil once it is answered
    NSDate *hangUp[kMost] = { nil };
    nfds_t count = 1;
    while (!atomic_load(&_closing)) {
        poll(fds, count, 20);
        for (nfds_t i = 1; i < count; i++) {
            const BOOL late = hangUp[i] && hangUp[i].timeIntervalSinceNow <= 0;
            if (fds[i].fd < 0 || !(late || fds[i].revents)) continue;
            uint8_t bytes[4096];
            const ssize_t n = late ? 0 : recv(fds[i].fd, bytes, sizeof bytes, 0);
            if (n <= 0) {
                close(fds[i].fd);
                fds[i].fd = -1;   // poll passes it over
                continue;
            }
            NSData *rest = [NSData dataWithBytes:bytes length:(NSUInteger)n];
            if (first[i]) {
                [first[i] appendData:rest];
                const uint8_t *p = first[i].bytes;
                const NSUInteger have = first[i].length, want = have < 4 ? 4 : (NSUInteger)(p[2] << 8 | p[3]);
                if (have < want) continue;
                rest = [first[i] subdataWithRange:NSMakeRange(want, have - want)];
                first[i] = nil;
                send(fds[i].fd, _answer.bytes, _answer.length, 0);
                if (_hangUpAfter > 0) hangUp[i] = [NSDate dateWithTimeIntervalSinceNow:_hangUpAfter];
            }
            [_lock lock];
            [_received appendData:rest];
            [_lock unlock];
        }
        if ((fds[0].revents & POLLIN) && count < kMost) {
            const int s = accept(listener, NULL, NULL);
            if (s < 0) continue;
            int one = 1;
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
            first[count] = [NSMutableData data];
            fds[count++] = (struct pollfd){ .fd = s, .events = POLLIN };
            [_lock lock];
            _connections++;
            [_lock unlock];
        }
    }
    for (nfds_t i = 0; i < count; i++)
        if (fds[i].fd >= 0) close(fds[i].fd);
    [_lock lock];
    _finished = YES;
    [_lock unlock];
}

- (int)connections {
    [_lock lock];
    const int n = _connections;
    [_lock unlock];
    return n;
}

/// What came after the first packet, from every connection so far.
- (NSData *)received {
    [_lock lock];
    NSData *copy = [_received copy];
    [_lock unlock];
    return copy;
}

- (void)close {
    atomic_store(&_closing, true);
    for (int i = 0; i < 1000; i++) {
        [_lock lock];
        const BOOL finished = _finished;
        [_lock unlock];
        if (finished) return;
        usleep(5000);
    }
}

@end

@interface RDPSessionTests : XCTestCase {
    RDPTestServer *_server;
    RDPCore *_core;
    RDPSession *_events;
    NSString *_sharedFolder;   // what the session shares, if anything
}
@end

@implementation RDPSessionTests

- (void)setUp {
    _events = [RDPSession new];
}

- (void)tearDown {
    [self close];
    rdptest_free(_server);
    _server = NULL;
    rdpprobe_restore_reconnect_timing();
}

// MARK: - Helpers

- (void)startServer:(RDPTestServerOptions)options {
    _server = rdptest_start(options);
    XCTAssert(_server != NULL, @"the test server did not start");
}

- (void)connect:(void (^)(SessionArgs *a))adjust {
    SessionArgs a = {
        .host = "127.0.0.1", .port = _server ? rdptest_port(_server) : 0,
        .user = "tester", .domain = "LAB", .password = "s3cret",
        .width = 800, .height = 600, .scale = 100,
    };
    if (adjust) adjust(&a);
    RDPCoreCallbacks cb = {0};
    cb.onConnected = s_connected;
    cb.onImage = s_image;
    cb.onDisconnected = s_disconnected;
    cb.onReconnecting = s_reconnecting;
    cb.onLegacyGraphicsSuggested = s_legacy;
    cb.onCursorShape = s_pointer_shape;
    cb.onCursorHidden = s_pointer_hidden;
    cb.onCursorDefault = s_pointer_default;
    cb.onVerifyCertificate = s_verify_certificate;
    if (!a.nobodyToAsk) cb.onServerWithoutTLS = s_server_without_tls;
    _core = rdpcore_create(a.host, a.port, a.user, a.domain, a.password, a.width, a.height, a.scale,
                           _sharedFolder.fileSystemRepresentation, a.legacyGraphics, cb,
                           (__bridge void *)_events);
    XCTAssert(_core != NULL);
    rdpcore_start(_core);
}

/// Stops the engine as closing the tab does, waits for it to end and frees it.
- (void)close {
    if (!_core) return;
    rdpcore_stop(_core);
    // Waited for here, polled, so that freeing (which joins the engine's thread) does not
    // block the test on a thread of lower QoS.
    [self waitForEnd:10];
    rdpcore_free(_core);
    _core = NULL;
}

/// Polled: the engine's and the server's threads run at a lower QoS than the test's, and a
/// blocking wait on them is reported as a priority inversion.
- (BOOL)waitUntil:(BOOL (^)(RDPSession *e))condition seconds:(double)seconds {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    for (;;) {
        [_events->lock lock];
        BOOL met = condition(_events);
        [_events->lock unlock];
        if (met) return YES;
        if (deadline.timeIntervalSinceNow <= 0) return NO;
        usleep(2000);
    }
}

- (BOOL)waitForEnd:(double)seconds {
    return [self waitUntil:^BOOL(RDPSession *e) { return e->ended > 0; } seconds:seconds];
}

/// Until the app is told the session is up and the server has it on the desktop; YES = both.
- (BOOL)waitForSession {
    [self waitUntil:^BOOL(RDPSession *e) { return e->connected > 0 || e->ended > 0; } seconds:20];
    [_events->lock lock];
    BOOL up = _events->connected > 0;
    NSString *why = _events->reasonKey, *error = _events->error;
    [_events->lock unlock];
    if (!up) {
        NSLog(@"Not connected: %@ (%@)", why, error);
        return NO;
    }
    return rdptest_wait_for_desktop(_server, 10);
}

/// Input the engine sends before its side of the connection is through can be dropped on
/// the way. Moves to 1,1 go out until the server has seen one, then everything is cleared:
/// what the server reads from then on is what the test sent.
- (BOOL)syncInput {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    RDPTestInput buffer[64];
    for (;;) {
        rdpcore_mouse_move(_core, 1, 1);
        usleep(20000);
        if (rdptest_take_input(_server, buffer, 64) > 0) break;
        if (deadline.timeIntervalSinceNow <= 0) return NO;
    }
    usleep(100000);
    while (rdptest_take_input(_server, buffer, 64) > 0) {}
    return YES;
}

/// What the server received, waited for until `count` events are in.
- (NSArray<NSString *> *)serverInput:(NSUInteger)count {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    RDPTestInput buffer[256];
    while (lines.count < count && deadline.timeIntervalSinceNow > 0) {
        int n = rdptest_take_input(_server, buffer, 256);
        [lines addObjectsFromArray:render_input(buffer, n)];
        if (n == 0) usleep(5000);
    }
    usleep(100000);   // anything more than expected shows up too
    [lines addObjectsFromArray:render_input(buffer, rdptest_take_input(_server, buffer, 256))];
    // Moves left over from syncInput.
    while (lines.count && [lines.firstObject isEqualToString:@"mouse 0x0800 1,1"]) [lines removeObjectAtIndex:0];
    return lines;
}

/// Whether the latest picture shows `bgra` (w x h, top row first) at x, y. Alpha is not
/// compared: the desktop has none.
- (BOOL)picture:(NSData *)bgra x:(int)x y:(int)y width:(int)w height:(int)h {
    if (!_events->image || x + w > _events->imageWidth || y + h > _events->imageHeight) return NO;
    const uint8_t *have = _events->image.bytes, *want = bgra.bytes;
    for (int row = 0; row < h; row++)
        for (int col = 0; col < w; col++) {
            const uint8_t *a = have + (size_t)(y + row) * (size_t)_events->imageStride + (size_t)(x + col) * 4;
            const uint8_t *b = want + ((size_t)row * w + col) * 4;
            if (a[0] != b[0] || a[1] != b[1] || a[2] != b[2]) return NO;
        }
    return YES;
}

- (NSArray<NSString *> *)pointerEvents:(NSUInteger)count {
    [self waitUntil:^BOOL(RDPSession *e) { return e->pointer.count >= count; } seconds:10];
    usleep(100000);
    [_events->lock lock];
    NSArray<NSString *> *events = [_events->pointer copy];
    [_events->lock unlock];
    return events;
}

/// The session ends without the user asking, for `reasonKey`, and is not tried again.
- (void)expectEnd:(NSString *)reasonKey {
    XCTAssertTrue([self waitForEnd:20], @"the session did not end");
    [_events->lock lock];
    NSString *reason = _events->reasonKey, *error = _events->error;
    NSArray *reconnecting = [_events->reconnecting copy];
    [_events->lock unlock];
    XCTAssertEqualObjects(reason, reasonKey, @"error: %@", error);
    XCTAssertEqualObjects(reconnecting, @[]);
}

// MARK: - Coming up

- (void)testTheSessionComesUpAtTheSizeAskedFor {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:^(SessionArgs *a) { a->width = 1024; a->height = 640; }];
    XCTAssertTrue([self waitForSession]);
    XCTAssertEqual(_events->width, 1024);
    XCTAssertEqual(_events->height, 640);
    RDPTestLogon logon;
    XCTAssertTrue(rdptest_logon(_server, &logon));
    XCTAssertEqual(logon.width, 1024);
    XCTAssertEqual(logon.height, 640);

    rdpcore_stop(_core);
    XCTAssertTrue([self waitForEnd:10]);
    XCTAssertNil(_events->error, @"closed by the user: nothing to report");
    XCTAssertNil(_events->reasonKey);
    XCTAssertEqualObjects(_events->reconnecting, @[]);
}

/// With TLS and no NLA the logon travels in the Client Info PDU, so the server sees exactly
/// what the engine sent. INFO_AUTOLOGON is what tells Windows to use it instead of showing
/// its own logon screen.
- (void)testTheAccountReachesTheServer {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:^(SessionArgs *a) {
        a->user = "Ana.Pop";
        a->domain = "CORP";
        a->password = "s3cret pa\xC8\x99\xC4\x83";   // ends in U+0219 U+0103, as UTF-8
    }];
    XCTAssertTrue([self waitForSession]);
    RDPTestLogon logon;
    XCTAssertTrue(rdptest_logon(_server, &logon));
    XCTAssertEqualObjects(@(logon.user), @"Ana.Pop");
    XCTAssertEqualObjects(@(logon.domain), @"CORP");
    XCTAssertEqualObjects(@(logon.password), @"s3cret pașă");
    XCTAssertTrue(logon.automatic, @"the server would ask for the password again");
    XCTAssertEqualObjects(_events->withoutTLS, @[], @"it has TLS");
}

/// The test server takes TLS, as a Windows with Network Level Authentication off does: there
/// the session comes up without a password, at Windows' own sign-in screen, and the server is
/// not asked to sign in by itself.
- (void)testWithoutAPasswordWindowsOwnSignInComesUp {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:^(SessionArgs *a) { a->password = NULL; }];
    XCTAssertTrue([self waitForSession]);
    RDPTestLogon logon;
    XCTAssertTrue(rdptest_logon(_server, &logon));
    XCTAssertEqualObjects(@(logon.user), @"tester");
    XCTAssertFalse(logon.automatic);
}

- (void)testAPictureFromTheServerReachesTheApp {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    NSData *tile = pattern(24, 16, 0x31);
    XCTAssertTrue(rdptest_paint(_server, 40, 30, 24, 16, tile.bytes));
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return [self picture:tile x:40 y:30 width:24 height:16]; }
                          seconds:10], @"the picture never showed the tile");
    // A second one elsewhere, the first one staying.
    NSData *other = pattern(8, 8, 0xA0);
    XCTAssertTrue(rdptest_paint(_server, 792, 592, 8, 8, other.bytes));
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) {
        return [self picture:other x:792 y:592 width:8 height:8] && [self picture:tile x:40 y:30 width:24 height:16];
    } seconds:10]);
    XCTAssertEqual(_events->imageWidth, 800);
    XCTAssertEqual(_events->imageHeight, 600);
}

// MARK: - Mouse and keyboard

- (void)testMouseAndKeyboardReachTheServerAsWindowsReadsThem {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    XCTAssertTrue([self syncInput], @"no input reached the server");

    rdpcore_mouse_move(_core, 100, 200);
    for (int button = 1; button <= 3; button++) {
        rdpcore_mouse_button(_core, button, true, 100, 200);
        rdpcore_mouse_button(_core, button, false, 101, 201);
    }
    rdpcore_scroll(_core, -3, 50, 60);
    rdpcore_scroll(_core, 1, 50, 60);
    rdpcore_key_special(_core, RDPCORE_KEY_ENTER, true);
    rdpcore_key_special(_core, RDPCORE_KEY_ENTER, false);
    rdpcore_key_special(_core, RDPCORE_KEY_LEFT, true);
    rdpcore_key_special(_core, RDPCORE_KEY_LEFT, false);
    rdpcore_key_scancode(_core, 0x1D, false, true);    // Ctrl
    rdpcore_key_scancode(_core, 0x2E, false, true);    // C
    rdpcore_key_scancode(_core, 0x2E, false, false);
    rdpcore_key_scancode(_core, 0x1D, false, false);
    rdpcore_key_unicode(_core, 0x0103, true);          // ă
    rdpcore_key_unicode(_core, 0x0103, false);

    NSArray *expected = @[
        @"mouse 0x0800 100,200",
        @"mouse 0x9000 100,200", @"mouse 0x1000 101,201",
        @"mouse 0xA000 100,200", @"mouse 0x2000 101,201",
        @"mouse 0xC000 100,200", @"mouse 0x4000 101,201",
        // Three notches down: two, then one, each a signed nine-bit rotation (-240, -120).
        @"mouse 0x0310 50,60", @"mouse 0x0388 50,60",
        @"mouse 0x0278 50,60",
        @"key 0x1C down", @"key 0x1C up",
        @"key 0x4B down ext", @"key 0x4B up ext",
        @"key 0x1D down", @"key 0x2E down", @"key 0x2E up", @"key 0x1D up",
        @"unicode 0x0103 down", @"unicode 0x0103 up",
    ];
    XCTAssertEqualObjects([self serverInput:expected.count], expected);
}

// MARK: - The pointer

- (void)testThePointerShapesTheServerSends {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    NSData *arrow = pattern(32, 32, 0x10), *beam = pattern(16, 16, 0x80);

    XCTAssertTrue(rdptest_pointer(_server, 0, 32, 32, 3, 5, arrow.bytes));
    XCTAssertTrue(rdptest_cached_pointer(_server, 0));      // the same shape again: not passed on
    XCTAssertTrue(rdptest_system_pointer(_server, true));
    XCTAssertTrue(rdptest_cached_pointer(_server, 0));      // after the hidden one it is news again
    XCTAssertTrue(rdptest_system_pointer(_server, false));
    XCTAssertTrue(rdptest_pointer(_server, 1, 16, 16, 0, 0, beam.bytes));
    XCTAssertTrue(rdptest_cached_pointer(_server, 1));
    XCTAssertTrue(rdptest_cached_pointer(_server, 0));
    XCTAssertTrue(rdptest_system_pointer(_server, true));   // marks the end

    NSArray *expected = @[
        @"shape 32x32 at 3,5", @"hidden", @"shape 32x32 at 3,5", @"default",
        @"shape 16x16 at 0,0", @"shape 32x32 at 3,5", @"hidden",
    ];
    XCTAssertEqualObjects([self pointerEvents:expected.count], expected);
    // The pixels as the server drew them: top row first, alpha straight (RDPClient
    // premultiplies them itself).
    XCTAssertEqualObjects(_events->pointerPixels, arrow);
}

// MARK: - Graphics pipeline on older Windows

- (void)testAnOlderServerGetsTheSessionRedoneWithoutTheGraphicsPipeline {
    [self startServer:(RDPTestServerOptions){ .modern = false }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return e->legacySuggested > 0; } seconds:5]);
    usleep(200000);
    XCTAssertEqual(_events->legacySuggested, 1);
}

- (void)testAWindows10ServerKeepsTheGraphicsPipeline {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    usleep(300000);
    XCTAssertEqual(_events->legacySuggested, 0);
}

- (void)testASessionWithoutThePipelineIsNotToldAgain {
    [self startServer:(RDPTestServerOptions){ .modern = false }];
    [self connect:^(SessionArgs *a) { a->legacyGraphics = 1; }];
    XCTAssertTrue([self waitForSession]);
    usleep(300000);
    XCTAssertEqual(_events->legacySuggested, 0);
}

// MARK: - The server changing things

- (void)testTheServerChangingTheDesktopSize {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    XCTAssertTrue(rdptest_resize(_server, 1280, 720));
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return e->connected >= 2; } seconds:10]);
    XCTAssertEqual(_events->width, 1280);
    XCTAssertEqual(_events->height, 720);
    // And it still paints, at the new size.
    XCTAssertTrue(rdptest_wait_for_desktop(_server, 10));
    NSData *tile = pattern(16, 16, 0x55);
    XCTAssertTrue(rdptest_paint(_server, 1264, 704, 16, 16, tile.bytes));
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return [self picture:tile x:1264 y:704 width:16 height:16]; }
                          seconds:10]);
}

// MARK: - How a session ends

- (void)testSigningOutEndsTheSessionForGood {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    XCTAssertTrue(rdptest_end(_server, kErrorInfoLogoff));
    [self expectEnd:@"RDP.Reason.SignedOut"];
    usleep(500000);
    XCTAssertEqual(rdptest_connections(_server), 1, @"a sign-out must not be reconnected");
}

/// Windows says why it ended a session (idle, taken over, an administrator) in a Set Error
/// Info PDU, which it sends only to a client whose core data carries
/// RNS_UD_CS_SUPPORT_ERRINFO_PDU (MS-RDPBCGR 2.2.5.1.1).
- (void)testTheEngineAsksWhyASessionEnds {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    RDPTestLogon logon;
    XCTAssertTrue(rdptest_logon(_server, &logon));
    XCTAssertTrue(logon.clientCapabilities & kSupportsErrorInfo, @"earlyCapabilityFlags 0x%04X",
                  logon.clientCapabilities);
}

/// The other side of the test above: what the server says reaches the app, each ending with
/// its own reason, and none of them is reconnected. Told nothing, the client would read the
/// bare disconnect PDU as a sign-out.
- (void)testWhatTheServerSaysIsPassedOn {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    const struct { uint32_t info; NSString *key; } cases[] = {
        { kErrorInfoIdleTimeout, @"RDP.Reason.IdleTimeout" },
        { kErrorInfoTakenOver, @"RDP.Reason.TakenOver" },
        { kErrorInfoByAdmin, @"RDP.Reason.ByAdmin" },
        { kErrorInfoServerShutdown, @"RDP.Reason.ServerShutdown" },
        { kErrorInfoServerReboot, @"RDP.Reason.ServerReboot" },
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        _events = [RDPSession new];
        [self connect:nil];
        XCTAssertTrue([self waitForSession]);
        XCTAssertTrue(rdptest_end(_server, cases[i].info));
        XCTAssertTrue([self waitForEnd:20], @"the session did not end");
        [_events->lock lock];
        NSString *reason = _events->reasonKey, *error = _events->error;
        NSArray *reconnecting = [_events->reconnecting copy];
        [_events->lock unlock];
        XCTAssertEqualObjects(reason, cases[i].key, @"error: %@", error);
        XCTAssertEqualObjects(reconnecting, @[]);
        [self close];
    }
    usleep(500000);
    XCTAssertEqual(rdptest_connections(_server), (int)(sizeof cases / sizeof cases[0]),
                   @"none of them is reconnected");
}

/// A certificate the app turns down ends the session with its own reason, not as a
/// connection error, and the account is never sent.
- (void)testARefusedCertificateIsTheReason {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    _events->refuseCertificate = YES;
    [self connect:nil];
    XCTAssertTrue([self waitForEnd:20], @"the session did not end");
    [_events->lock lock];
    NSString *reason = _events->reasonKey, *error = _events->error;
    int asked = _events->certificatesAsked, connected = _events->connected;
    [_events->lock unlock];
    XCTAssertEqualObjects(reason, @"RDP.Reason.CertificateRejected", @"error: %@", error);
    XCTAssertEqual(asked, 1, @"asked once, not again for the same refusal");
    XCTAssertEqual(connected, 0);
}

/// The same when a dropped session comes back to another certificate: the refusal is an answer,
/// not a network that failed, so nothing is tried again.
- (void)testACertificateRefusedAfterADropIsTheEnd {
    rdpprobe_shorten_reconnect_timing(20, 30000);
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    [_events->lock lock];
    _events->refuseCertificate = YES;
    [_events->lock unlock];
    rdptest_change_certificate(_server);
    XCTAssertTrue(rdptest_hang_up(_server));
    XCTAssertTrue([self waitForEnd:20], @"the session did not end");
    XCTAssertEqualObjects(_events->reasonKey, @"RDP.Reason.CertificateRejected", @"error: %@", _events->error);
    XCTAssertEqual(_events->certificatesAsked, 2);
    XCTAssertEqualObjects(_events->reconnecting, (@[ @0, @1 ]));
    XCTAssertEqual(rdptest_activations(_server), 1, @"signed in after the refusal");
}

// MARK: - A server without TLS

/// X.224 Connection Confirm without a word about protocols, as a Windows from before TLS in
/// Remote Desktop gives.
static NSData *old_servers_answer(void) {
    static const uint8_t confirm[] = { 0x03, 0x00, 0x00, 0x0B, 0x06, 0xD0, 0x00, 0x00, 0x12, 0x34, 0x00 };
    return [NSData dataWithBytes:confirm length:sizeof confirm];
}

- (BOOL)waitForTheQuestion {
    [self waitUntil:^BOOL(RDPSession *e) { return e->withoutTLS.count > 0 || e->ended > 0; } seconds:20];
    [_events->lock lock];
    const BOOL asked = _events->withoutTLS.count > 0;
    [_events->lock unlock];
    return asked;
}

/// While the app has not answered, nothing more goes to the server, whatever is done in the
/// tab meanwhile (from the main thread, which the engine must not hold up), and after a no
/// nothing ever does.
- (void)testAServerWithoutTLSGetsNothingUntilTheAppAgrees {
    HandServer *server = [[HandServer alloc] initWithAnswer:old_servers_answer() hangUpAfter:0];
    _events->holdWithoutTLS = dispatch_semaphore_create(0);
    _events->refuseWithoutTLS = YES;
    [self connect:^(SessionArgs *a) { a->port = server.port; }];
    XCTAssertTrue([self waitForTheQuestion], @"not asked: %@ (%@)", _events->reasonKey, _events->error);

    NSDate *before = [NSDate date];
    rdpcore_mouse_move(_core, 10, 20);
    rdpcore_mouse_button(_core, 1, true, 10, 20);
    rdpcore_key_special(_core, RDPCORE_KEY_ENTER, true);
    rdpcore_resize(_core, 1024, 768, 100);
    XCTAssertFalse(rdpcore_clipboard_announce(_core, true, false, false));
    XCTAssertLessThan(-before.timeIntervalSinceNow, 1.0, @"the main thread waited for the answer");
    usleep(300000);
    XCTAssertEqualObjects(server.received, [NSData data]);

    dispatch_semaphore_signal(_events->holdWithoutTLS);
    [self expectEnd:@"RDP.Reason.NoTLS"];
    XCTAssertNil(_events->error, @"FreeRDP's own wording would say that someone cancelled");
    XCTAssertEqual(_events->connected, 0);
    usleep(300000);
    XCTAssertEqualObjects(server.received, [NSData data]);
    XCTAssertEqual(server.connections, 1);
    XCTAssertEqualObjects(_events->withoutTLS, (@[ [NSString stringWithFormat:@"127.0.0.1:%d", server.port] ]));
    [server close];
}

/// The same with a server that says in so many words that it has no TLS (an xrdp set up that
/// way): nobody signs in there.
- (void)testARefusedServerWithoutTLSIsTheReason {
    [self startServer:(RDPTestServerOptions){ .modern = true, .noTLS = true }];
    _events->refuseWithoutTLS = YES;
    [self connect:nil];
    [self expectEnd:@"RDP.Reason.NoTLS"];
    XCTAssertNil(_events->error);
    const int connections = rdptest_connections(_server);
    usleep(500000);
    XCTAssertEqual(rdptest_connections(_server), connections, @"tried again");
    XCTAssertEqual(_events->withoutTLS.count, 1u, @"asked once");
    XCTAssertEqual(_events->certificatesAsked, 0);
    XCTAssertEqual(_events->connected, 0);
    XCTAssertEqual(rdptest_activations(_server), 0);
}

- (void)testAServerWithoutTLSThatTheAppTakesHasItsSession {
    [self startServer:(RDPTestServerOptions){ .modern = true, .noTLS = true }];
    [self connect:^(SessionArgs *a) {
        a->user = "Ana.Pop";
        a->domain = "CORP";
    }];
    XCTAssertTrue([self waitForSession]);
    RDPTestLogon logon;
    XCTAssertTrue(rdptest_logon(_server, &logon));
    XCTAssertEqualObjects(@(logon.user), @"Ana.Pop");
    XCTAssertEqualObjects(@(logon.domain), @"CORP");
    XCTAssertTrue(logon.automatic);
    NSData *tile = pattern(24, 16, 0x31);
    XCTAssertTrue(rdptest_paint(_server, 40, 30, 24, 16, tile.bytes));
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return [self picture:tile x:40 y:30 width:24 height:16]; }
                          seconds:10]);
    XCTAssertTrue([self syncInput], @"no input reached the server");
    XCTAssertEqual(_events->withoutTLS.count, 1u);
    XCTAssertEqual(_events->certificatesAsked, 0);
}

/// Without a saved password too: what is typed at Windows' own sign-in screen goes the same way.
- (void)testWithoutAPasswordAServerWithoutTLSIsAskedAboutToo {
    [self startServer:(RDPTestServerOptions){ .modern = true, .noTLS = true }];
    [self connect:^(SessionArgs *a) { a->password = NULL; }];
    XCTAssertTrue([self waitForSession]);
    XCTAssertEqual(_events->withoutTLS.count, 1u);
    RDPTestLogon logon;
    XCTAssertTrue(rdptest_logon(_server, &logon));
    XCTAssertFalse(logon.automatic);
}

- (void)testWithNobodyToAskAServerWithoutTLSIsRefused {
    HandServer *server = [[HandServer alloc] initWithAnswer:old_servers_answer() hangUpAfter:0];
    [self connect:^(SessionArgs *a) {
        a->port = server.port;
        a->nobodyToAsk = YES;
    }];
    [self expectEnd:@"RDP.Reason.NoTLS"];
    XCTAssertEqualObjects(server.received, [NSData data]);
    [server close];
}

/// The session drops, and what answers next has no TLS: the account must not follow it there.
/// A no ends it, without the other tries.
- (void)testASessionThatComesBackWithoutTLSIsAskedAbout {
    rdpprobe_shorten_reconnect_timing(20, 30000);
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    XCTAssertEqualObjects(_events->withoutTLS, @[]);
    _events->refuseWithoutTLS = YES;
    rdptest_drop_tls(_server);
    XCTAssertTrue(rdptest_hang_up(_server));
    XCTAssertTrue([self waitForEnd:20], @"the session did not end");
    XCTAssertEqualObjects(_events->reasonKey, @"RDP.Reason.NoTLS", @"error: %@", _events->error);
    XCTAssertNil(_events->error);
    XCTAssertEqual(_events->withoutTLS.count, 1u);
    XCTAssertEqualObjects(_events->reconnecting, (@[ @0, @1 ]));
    XCTAssertEqual(rdptest_activations(_server), 1, @"signed in without TLS");
}

- (void)testEveryNewConnectionWithoutTLSIsAskedAbout {
    rdpprobe_shorten_reconnect_timing(20, 30000);
    [self startServer:(RDPTestServerOptions){ .modern = true, .noTLS = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    XCTAssertTrue(rdptest_hang_up(_server));
    [self waitForTheNextSession];
    XCTAssertEqual(_events->withoutTLS.count, 2u);
    XCTAssertEqual(_events->ended, 0, @"error: %@", _events->error);
}

/// A server of a farm may send the session on to one without TLS.
- (void)testARedirectionToAServerWithoutTLSIsAskedAbout {
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    _events->refuseWithoutTLS = YES;
    rdptest_drop_tls(_server);
    XCTAssertTrue(rdptest_redirect(_server, "tester", "LAB"));
    [self expectEnd:@"RDP.Reason.NoTLS"];
    XCTAssertNil(_events->error);
    XCTAssertEqual(_events->withoutTLS.count, 1u);
    XCTAssertEqual(rdptest_activations(_server), 1, @"signed in without TLS");
}

- (void)testATabClosedWhileTheQuestionIsUp {
    HandServer *server = [[HandServer alloc] initWithAnswer:old_servers_answer() hangUpAfter:0];
    _events->holdWithoutTLS = dispatch_semaphore_create(0);
    [self connect:^(SessionArgs *a) { a->port = server.port; }];
    XCTAssertTrue([self waitForTheQuestion]);
    // The app takes the question down, which counts as a no.
    _events->refuseWithoutTLS = YES;
    rdpcore_stop(_core);
    dispatch_semaphore_signal(_events->holdWithoutTLS);
    XCTAssertTrue([self waitForEnd:5]);
    XCTAssertEqualObjects(server.received, [NSData data]);
    XCTAssertEqual(server.connections, 1);
    [server close];
}

/// The server need not wait as long as the reader does: once it is gone, a yes finds it on a
/// new connection, about which the app is asked again.
- (void)testAServerThatHangsUpWhileTheQuestionIsUp {
    HandServer *server = [[HandServer alloc] initWithAnswer:old_servers_answer() hangUpAfter:0.2];
    _events->holdWithoutTLS = dispatch_semaphore_create(0);
    [self connect:^(SessionArgs *a) { a->port = server.port; }];
    XCTAssertTrue([self waitForTheQuestion]);
    usleep(600000);
    dispatch_semaphore_signal(_events->holdWithoutTLS);
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return e->withoutTLS.count > 1 || e->ended > 0; } seconds:20]);
    XCTAssertEqual(_events->withoutTLS.count, 2u, @"%@ (%@)", _events->reasonKey, _events->error);
    dispatch_semaphore_signal(_events->holdWithoutTLS);
    XCTAssertTrue([self waitForEnd:20]);
    XCTAssertNotEqualObjects(_events->reasonKey, @"RDP.Reason.NoTLS");
    XCTAssertGreaterThan(server.received.length, 0u, @"after a yes the connection goes on");
    [server close];
}

/// Something else on the port, SSH for one, is no old Windows.
- (void)testAPortThatIsNotRDPIsNotTakenForAnOldServer {
    // sshd hangs up on what is no SSH greeting.
    HandServer *server = [[HandServer alloc] initWithAnswer:[@"SSH-2.0-OpenSSH_10.0\r\n" dataUsingEncoding:NSASCIIStringEncoding]
                                               hangUpAfter:0.1];
    [self connect:^(SessionArgs *a) { a->port = server.port; }];
    XCTAssertTrue([self waitForEnd:20]);
    XCTAssertEqualObjects(_events->withoutTLS, @[]);
    XCTAssertNotEqualObjects(_events->reasonKey, @"RDP.Reason.NoTLS");
    XCTAssertEqualObjects(server.received, [NSData data]);
    [server close];
}

// MARK: - Drops

/// RDPView takes the "Reconnecting" notice down at the next picture, so a picture is what
/// has to come through the new connection.
- (void)testADroppedConnectionComesBackByItself {
    [self startServer:(RDPTestServerOptions){ .modern = true, .hangUpFirstSession = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (rdptest_activations(_server) < 2 && deadline.timeIntervalSinceNow > 0) usleep(5000);
    XCTAssertEqual(rdptest_activations(_server), 2, @"the session did not come back");
    XCTAssertEqual(rdptest_connections(_server), 2);
    XCTAssertTrue(rdptest_wait_for_desktop(_server, 10));
    // "Reconnecting" first, then "attempt 1 of 10".
    XCTAssertEqualObjects(_events->reconnecting, (@[ @0, @1 ]));
    XCTAssertEqual(_events->ended, 0, @"error: %@", _events->error);
    RDPTestLogon logon;
    XCTAssertTrue(rdptest_logon(_server, &logon));
    XCTAssertEqualObjects(@(logon.user), @"tester");
    NSData *tile = pattern(16, 16, 0x66);
    XCTAssertTrue(rdptest_paint(_server, 0, 0, 16, 16, tile.bytes));
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return [self picture:tile x:0 y:0 width:16 height:16]; }
                          seconds:10], @"no picture after the reconnect");
}

/// A server that takes every session and drops it straight after (the network between is
/// fine; the session is not): each try gets through, yet each session that comes back and
/// drops at once counts as a failed try, two seconds after the one before.
- (void)testAServerThatDropsEverySessionIsNotHammered {
    [self startServer:(RDPTestServerOptions){ .modern = true, .hangUpEverySession = true }];
    [self connect:nil];
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return e->connected > 0 || e->ended > 0; } seconds:20]);
    usleep(3000000);
    XCTAssertLessThanOrEqual(rdptest_connections(_server), 4, @"connections in three seconds");
    // Closing the tab still ends it, pause or not.
    NSDate *asked = [NSDate date];
    rdpcore_stop(_core);
    XCTAssertTrue([self waitForEnd:10]);
    XCTAssertLessThan(-asked.timeIntervalSinceNow, 3.0);
    XCTAssertNil(_events->error);
}

/// ... and once the ten tries are used up the tab says the server closed the session: the
/// computer answered every time, so "did not answer on its port" would send the user to check
/// the wrong thing.
- (void)testAServerThatKeepsDroppingIsGivenUpOn {
    rdpprobe_shorten_reconnect_timing(20, 30000);
    [self startServer:(RDPTestServerOptions){ .modern = true, .hangUpEverySession = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForEnd:30], @"still reconnecting");
    // The first drop starts the count; ten tries come back and drop again.
    XCTAssertEqualObjects(_events->reconnecting, (@[ @0, @1, @2, @3, @4, @5, @6, @7, @8, @9, @10 ]));
    XCTAssertEqual(rdptest_connections(_server), 11);
    XCTAssertEqualObjects(_events->reasonKey, @"RDP.Reason.Closed", @"%@", _events->error);
}

/// A computer that goes away mid-session gets the ten tries too, and then the tab says it did
/// not answer.
- (void)testAComputerThatIsGoneIsGivenUpOn {
    rdpprobe_shorten_reconnect_timing(20, 30000);
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:nil];
    XCTAssertTrue([self waitForSession]);
    rdptest_free(_server);   // stops listening, then drops the session without a word
    _server = NULL;
    XCTAssertTrue([self waitForEnd:30], @"still reconnecting");
    XCTAssertEqualObjects(_events->reconnecting, (@[ @0, @1, @2, @3, @4, @5, @6, @7, @8, @9, @10 ]));
    XCTAssertEqualObjects(_events->reasonKey, @"RDP.Reason.Unreachable", @"%@", _events->error);
}

/// A session that came back and stayed up a while is a session that works: when it drops
/// later, the count starts again rather than going on.
- (void)testASessionThatStaysUpStartsTheCountAgain {
    // 0: every session that came back has stayed up long enough. The engine times a session
    // from the moment its reconnect returns, which can come late in the 100 ms the server
    // waits before hanging up (a CI runner saw one session up for 8 ms), so any longer time
    // would test the machine's speed. A session that drops sooner than the time set is
    // testAServerThatKeepsDroppingIsGivenUpOn's.
    rdpprobe_shorten_reconnect_timing(20, 0);
    [self startServer:(RDPTestServerOptions){ .modern = true, .hangUpEverySession = true }];
    [self connect:nil];
    XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return rdptest_connections(self->_server) > 13 || e->ended > 0; }
                          seconds:20]);
    XCTAssertGreaterThan(rdptest_connections(_server), 13, @"it gave up: %@", _events->reasonKey);
    [_events->lock lock];
    NSArray *reconnecting = [_events->reconnecting copy];
    [_events->lock unlock];
    XCTAssertEqualObjects([reconnecting subarrayWithRange:NSMakeRange(0, 4)], (@[ @0, @1, @0, @1 ]));
}

// MARK: - What the diagnostic log gives away
//
// The log is asked for in public issues. The library writes into it whom the server logged on
// and the cookie that picks the session up again without a password; the engine cuts them out.
// An update of the library that words those lines differently fails here.

static const char *const kLogUser = "invented.user", *const kLogDomain = "INVENTED-DOMAIN",
                  *const kLogPassword = "invented-password";

/// The diagnostic log of a session of that account, with what `act` does to it once it is up.
- (NSString *)logOfASession:(void (^)(void))act {
    const uint32_t level = rdpprobe_log_level();
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:dir
                                          withIntermediateDirectories:YES
                                                           attributes:nil
                                                                error:NULL]);
    rdpcore_set_diagnostic_logging(1, dir.fileSystemRepresentation);
    [self startServer:(RDPTestServerOptions){ .modern = true }];
    [self connect:^(SessionArgs *a) {
        a->user = kLogUser;
        a->domain = kLogDomain;
        a->password = kLogPassword;
    }];
    XCTAssertTrue([self waitForSession]);
    act();
    [self close];
    rdpcore_set_diagnostic_logging(0, NULL);
    XCTAssertTrue(rdpcore_diagnostic_log_wait_idle(30));
    rdpprobe_set_log_level(level);
    NSString *log = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"mRemoteNXT.log"]
                                              encoding:NSUTF8StringEncoding
                                                 error:NULL];
    [NSFileManager.defaultManager removeItemAtPath:dir error:NULL];
    return log;
}

/// The session ended and another took its place: a reconnect, or a redirection.
- (void)waitForTheNextSession {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (rdptest_activations(_server) < 2 && deadline.timeIntervalSinceNow > 0) usleep(5000);
    XCTAssertEqual(rdptest_activations(_server), 2, @"the session did not come back");
}

/// Every one of `lines` is in the log (after its prefix, to the end of the line), and nowhere
/// in it is there the account or anything as long as a cookie in hex.
- (void)expect:(NSArray<NSString *> *)lines andNothingPrivateIn:(NSString *)log {
    NSMutableSet<NSString *> *said = [NSMutableSet set];
    NSRegularExpression *cookie = [NSRegularExpression regularExpressionWithPattern:@"[0-9A-Fa-f]{32}"
                                                                            options:0
                                                                              error:NULL];
    for (NSString *line in [log componentsSeparatedByString:@"\n"]) {
        // The test server's own, about what it read: the app has no server in it.
        if ([line containsString:@"[nego_read_request_token_or_cookie]"]) continue;
        for (NSString *value in @[ @(kLogUser), @(kLogDomain), @(kLogPassword) ])
            XCTAssertFalse([line localizedCaseInsensitiveContainsString:value], @"%@", line);
        XCTAssertEqual([cookie numberOfMatchesInString:line options:0 range:NSMakeRange(0, line.length)],
                       (NSUInteger)0, @"%@", line);
        NSRange prefix = [line rangeOfString:@"]: "];
        if (prefix.length) [said addObject:[line substringFromIndex:NSMaxRange(prefix)]];
    }
    for (NSString *line in lines)
        XCTAssertTrue([said containsObject:line], @"not in the log: %@", line);
}

- (void)testTheLogLeavesOutTheAccountAndTheReconnectCookie {
    NSString *log = [self logOfASession:^{
        static const uint8_t cookie[16] = { 0x1A, 0x2B, 0x3C, 0x4D, 0x5E, 0x6F, 0x70, 0x81,
                                            0x92, 0xA3, 0xB4, 0xC5, 0xD6, 0xE7, 0xF8, 0x09 };
        XCTAssertTrue(rdptest_save_session(self->_server, kLogUser, kLogDomain, 7, cookie));
        // Once what was painted after it shows, the client has read it.
        NSData *tile = pattern(16, 16, 0x66);
        XCTAssertTrue(rdptest_paint(self->_server, 0, 0, 16, 16, tile.bytes));
        XCTAssertTrue([self waitUntil:^BOOL(RDPSession *e) { return [self picture:tile x:0 y:0 width:16 height:16]; }
                              seconds:10]);
        // Coming back from a drop, the client answers with the cookie.
        XCTAssertTrue(rdptest_hang_up(self->_server));
        [self waitForTheNextSession];
    }];
    [self expect:@[
        @"LogonInfoV2: SessionId: 0x00000007 UserName: [<hidden>] Domain: [<hidden>]",
        @"Logon Info V2 [<hidden> [7]]",
        @"ServerAutoReconnectCookie: Version: 1 LogonId: 7 SecurityVerifier: <hidden>",
        @"ClientAutoReconnectCookie: Version: 1 LogonId: 7 ArcRandomBits: <hidden>",
    ] andNothingPrivateIn:log];
}

/// A farm of servers sends a session on to another one, with the account in the message.
- (void)testTheLogLeavesOutTheAccountOfARedirection {
    NSString *log = [self logOfASession:^{
        XCTAssertTrue(rdptest_redirect(self->_server, kLogUser, kLogDomain));
        [self waitForTheNextSession];
    }];
    [self expect:@[ @"Username: <hidden>", @"Domain: <hidden>" ] andNothingPrivateIn:log];
}

- (void)testTheLogHasALabelInPlaceOfTheSharedFolder {
    rdpprobe_forget_log_names();
    _sharedFolder = [NSTemporaryDirectory() stringByAppendingPathComponent:@"Invented"];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:_sharedFolder
                                          withIntermediateDirectories:YES
                                                           attributes:nil
                                                                error:NULL]);
    NSString *log = [self logOfASession:^{}];
    [NSFileManager.defaultManager removeItemAtPath:_sharedFolder error:NULL];
    [self expect:@[ @"Loading device service drive [<folder 1>] (static)" ] andNothingPrivateIn:log];
    XCTAssertFalse([log containsString:@"Invented"]);
}

// MARK: - Getting nowhere

- (void)testAPortNothingListensOnIsUnreachable {
    const int port = closed_port();
    [self connect:^(SessionArgs *a) { a->port = port; }];
    [self expectEnd:@"RDP.Reason.Unreachable"];
}

- (void)testAHostThatDoesNotExistIsNotFound {
    [self connect:^(SessionArgs *a) { a->host = "no-such-host.invalid"; a->port = 3389; }];
    [self expectEnd:@"RDP.Reason.HostNotFound"];
}

/// The connection is taken, then nothing is ever said: closing the tab must not wait for it.
- (void)testAServerThatNeverAnswersCanStillBeClosed {
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET };
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof a;
    XCTAssertTrue(listener >= 0 && bind(listener, (struct sockaddr *)&a, sizeof a) == 0 && listen(listener, 4) == 0 &&
                  getsockname(listener, (struct sockaddr *)&a, &len) == 0);
    const int port = ntohs(a.sin_port);
    [self connect:^(SessionArgs *args) { args->port = port; }];
    usleep(500000);   // the client now waits for the server's answer to its first PDU
    NSDate *asked = [NSDate date];
    rdpcore_stop(_core);
    XCTAssertTrue([self waitForEnd:10]);
    XCTAssertLessThan(-asked.timeIntervalSinceNow, 2.0, @"closing a tab must not wait for the server");
    XCTAssertNil(_events->reasonKey, @"error: %@", _events->error);
    close(listener);
}

@end
