/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// The VNC engine (App/VNC/VNCCore.c, over the vendored LibVNCClient) against FakeVNCServer.
// Each test plays one server step by step and checks both ends: what the server received,
// and what the app was told through the engine's callbacks.

#import <XCTest/XCTest.h>
#import <CommonCrypto/CommonCrypto.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <openssl/bn.h>
#include <sys/socket.h>
#include <unistd.h>
#include <zlib.h>

#include "FakeVNCServer.h"
#include "LogPrivacy.h"
#include "RDPProbe.h"
#include "VNCCore.h"

// What the app sends when Hextile is chosen (MRNGCore's VNCEncoding.libVNCList).
static const char *const kEncodings = "hextile copyrect tight zrle zlib corre rre raw";

// MARK: - What the app is told

/// What is said when the engine asks whether the server may have the password.
typedef NS_ENUM(int, LogonReply) {
    REPLY_YES,
    REPLY_NO,
    REPLY_LATER,       // left to the test
    NOBODY_TO_ASK,     // no callback at all
};

/// The engine's callbacks, collected. Every field is read and written with `lock` held.
@interface VNCEvents : NSObject {
@public
    NSLock *lock;
    int connected;
    int width, height;
    NSString *desktopName;
    BOOL serverIsMac;
    NSData *image;               // the latest picture, B G R X
    int imageWidth, imageHeight, imageStride;
    NSData *cursor;              // the latest pointer shape, premultiplied B G R A
    int cursorWidth, cursorHeight, hotX, hotY;
    NSMutableArray<NSString *> *clipboard;
    int ended;
    NSString *error;
    NSString *reasonKey;
    LogonReply reply;            // set before the connection starts, like `core`, or while it waits
    VNCCore *core;
    int asked;
    BOOL askedVerified, askedPasswordSent;
}
@end

@implementation VNCEvents
- (instancetype)init {
    if ((self = [super init])) {
        lock = [NSLock new];
        clipboard = [NSMutableArray array];
    }
    return self;
}
@end

static void vnc_connected(void *ctx, int width, int height, const char *name, bool mac) {
    @autoreleasepool {
        VNCEvents *e = (__bridge VNCEvents *)ctx;
        NSString *n = @(name ? name : "");
        [e->lock lock];
        e->connected++;
        e->width = width;
        e->height = height;
        e->desktopName = n;
        e->serverIsMac = mac;
        [e->lock unlock];
    }
}

static void vnc_image(void *ctx, const uint8_t *bgrx, int width, int height, int stride) {
    @autoreleasepool {
        VNCEvents *e = (__bridge VNCEvents *)ctx;
        NSData *copy = [NSData dataWithBytes:bgrx length:(size_t)stride * (size_t)height];
        [e->lock lock];
        e->image = copy;
        e->imageWidth = width;
        e->imageHeight = height;
        e->imageStride = stride;
        [e->lock unlock];
    }
}

static void vnc_cursor(void *ctx, const uint8_t *bgra, int width, int height, int hotX, int hotY) {
    @autoreleasepool {
        VNCEvents *e = (__bridge VNCEvents *)ctx;
        NSData *copy = [NSData dataWithBytes:bgra length:(size_t)width * (size_t)height * 4];
        [e->lock lock];
        e->cursor = copy;
        e->cursorWidth = width;
        e->cursorHeight = height;
        e->hotX = hotX;
        e->hotY = hotY;
        [e->lock unlock];
    }
}

static void vnc_clipboard(void *ctx, const char *utf8) {
    @autoreleasepool {
        VNCEvents *e = (__bridge VNCEvents *)ctx;
        NSString *text = [NSString stringWithUTF8String:utf8] ?: @"<not UTF-8>";
        [e->lock lock];
        [e->clipboard addObject:text];
        [e->lock unlock];
    }
}

static void vnc_ended(void *ctx, const char *error, const char *reasonKey) {
    @autoreleasepool {
        VNCEvents *e = (__bridge VNCEvents *)ctx;
        NSString *err = error ? ([NSString stringWithUTF8String:error] ?: @"<not UTF-8>") : nil;
        NSString *reason = reasonKey ? @(reasonKey) : nil;
        [e->lock lock];
        e->ended++;
        e->error = err;
        e->reasonKey = reason;
        [e->lock unlock];
    }
}

static void vnc_logon(void *ctx, bool verified, bool passwordSent) {
    @autoreleasepool {
        VNCEvents *e = (__bridge VNCEvents *)ctx;
        [e->lock lock];
        e->asked++;
        e->askedVerified = verified;
        e->askedPasswordSent = passwordSent;
        LogonReply reply = e->reply;
        [e->lock unlock];
        if (reply != REPLY_LATER) vnccore_answer_logon(e->core, reply == REPLY_YES);
    }
}

/// dispatch_semaphore_wait, polled. The engine's and the server's threads run at a lower QoS
/// than the test's, and a blocking wait on them is reported as a priority inversion, an
/// issue XCTExpectFailure would then count as the failure it expects.
static long take(dispatch_semaphore_t s, double seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (dispatch_semaphore_wait(s, DISPATCH_TIME_NOW) != 0) {
        if (deadline.timeIntervalSinceNow <= 0) return -1;
        usleep(2000);
    }
    return 0;
}

/// Whether the latest picture shows `rgb` (0xRRGGBB, w*h of them, top row first).
static BOOL picture_is(VNCEvents *e, int w, int h, const uint32_t *rgb) {
    if (!e->image || e->imageWidth != w || e->imageHeight != h) return NO;
    const uint8_t *p = e->image.bytes;
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            const uint8_t *px = p + (size_t)y * (size_t)e->imageStride + (size_t)x * 4;
            uint32_t c = rgb[y * w + x];
            if (px[0] != (c & 0xFF) || px[1] != ((c >> 8) & 0xFF) || px[2] != ((c >> 16) & 0xFF)) return NO;
        }
    }
    return YES;
}

// MARK: - The server's side

typedef void (^Scenario)(FakeVNC *server);

static void run_scenario(FakeVNC *server, void *ctx) {
    @autoreleasepool {
        ((__bridge Scenario)ctx)(server);
    }
}

/// The opening most tests share: the given version, no logon, a desktop of w x h, then the
/// three messages a client sends before anything else, which must come in this order.
static bool open_session(FakeVNC *s, const char *serverVersion, int w, int h, const char *name,
                         FakeVNCMessage *format, FakeVNCMessage *encodings, FakeVNCMessage *request) {
    char version[13];
    uint8_t chosen = 0;
    const uint8_t none[] = { 1 };
    FakeVNCMessage a, b, c;
    if (!fakevnc_version(s, serverVersion, version)) return false;
    if (!fakevnc_offer(s, none, 1, &chosen) || chosen != 1) return false;
    if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, w, h, name, NULL)) return false;
    if (!fakevnc_next(s, format ? format : &a) || !fakevnc_next(s, encodings ? encodings : &b) ||
        !fakevnc_next(s, request ? request : &c))
        return false;
    return (format ? format : &a)->type == FAKEVNC_SET_PIXEL_FORMAT &&
           (encodings ? encodings : &b)->type == FAKEVNC_SET_ENCODINGS &&
           (request ? request : &c)->type == FAKEVNC_UPDATE_REQUEST;
}

static bool has_encoding(const FakeVNCMessage *m, int32_t encoding) {
    for (int i = 0; i < m->encodingCount; i++)
        if (m->encodings[i] == encoding) return true;
    return false;
}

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

static NSString *c_field(const uint8_t *bytes, size_t size) {
    return [[NSString alloc] initWithBytes:bytes length:strnlen((const char *)bytes, size)
                                  encoding:NSUTF8StringEncoding];
}

// MARK: - Rectangles sent byte by byte, so that one can be wrong

// The encodings a rectangle can be in. The library decodes all of them, asked for or not.
enum { TIGHT = 7, TRLE = 15, ZRLE = 16, ULTRAZIP = (int32_t)0xFFFF0009 };

static bool send_u8(FakeVNC *s, unsigned v) {
    uint8_t b = (uint8_t)v;
    return fakevnc_send(s, &b, 1);
}

static bool send_u16(FakeVNC *s, unsigned v) {
    uint16_t n = htons((uint16_t)v);
    return fakevnc_send(s, &n, 2);
}

static bool send_u32(FakeVNC *s, uint32_t v) {
    v = htonl(v);
    return fakevnc_send(s, &v, 4);
}

static bool send_data(FakeVNC *s, NSData *d) {
    return d && fakevnc_send(s, d.bytes, d.length);
}

/// The start of a FramebufferUpdate with one rectangle; what is in it comes after.
static bool begin_rect(FakeVNC *s, int x, int y, int w, int h, int32_t encoding) {
    const uint8_t head[4] = { 0, 0, 0, 1 };
    return fakevnc_send(s, head, 4) && send_u16(s, (unsigned)x) && send_u16(s, (unsigned)y) &&
           send_u16(s, (unsigned)w) && send_u16(s, (unsigned)h) && send_u32(s, (uint32_t)encoding);
}

/// A length as Tight writes it: seven bits a byte, the lowest first, eight in a third byte.
static bool send_tight_length(FakeVNC *s, unsigned n) {
    if (n < 0x80) return send_u8(s, n);
    if (n < 0x4000) return send_u8(s, (n & 0x7F) | 0x80) && send_u8(s, n >> 7);
    return send_u8(s, (n & 0x7F) | 0x80) && send_u8(s, ((n >> 7) & 0x7F) | 0x80) && send_u8(s, n >> 14);
}

/// `n` bytes through a stream that goes on from one rectangle to the next, as servers keep
/// theirs: flushed, not finished.
static NSData *deflated(z_stream *z, const void *bytes, size_t n) {
    NSMutableData *out = [NSMutableData dataWithLength:n + 1024];
    z->next_in = (Bytef *)bytes;
    z->avail_in = (uInt)n;
    z->next_out = out.mutableBytes;
    z->avail_out = (uInt)out.length;
    if (deflate(z, Z_SYNC_FLUSH) != Z_OK || z->avail_in) return nil;
    out.length -= z->avail_out;
    return out;
}

/// A ZRLE rectangle of one tile, at the top left. All of a session's go through one stream.
static bool send_zrle_tile(FakeVNC *s, z_stream *z, int side, NSData *tile) {
    NSData *packed = deflated(z, tile.bytes, tile.length);
    return packed && begin_rect(s, 0, 0, side, side, ZRLE) && send_u32(s, (uint32_t)packed.length) &&
           send_data(s, packed);
}

/// Pixels of one colour (0xRRGGBB), three bytes each: red first, as Tight has them, or
/// blue first, as the engine's own format has them in TRLE and ZRLE.
static NSData *solid(uint32_t rgb, int pixels, bool redFirst) {
    NSMutableData *d = [NSMutableData dataWithLength:(size_t)pixels * 3];
    uint8_t *p = d.mutableBytes;
    for (int i = 0; i < pixels; i++, p += 3) {
        p[redFirst ? 0 : 2] = (uint8_t)(rgb >> 16);
        p[1] = (uint8_t)(rgb >> 8);
        p[redFirst ? 2 : 0] = (uint8_t)rgb;
    }
    return d;
}

/// Up to 238 bytes as LZO1X, which UltraZip is compressed with: one run of them as they are,
/// then the end mark.
static NSData *lzo_stored(NSData *bytes) {
    const uint8_t run = (uint8_t)(17 + bytes.length), end[3] = { 0x11, 0, 0 };
    NSMutableData *d = [NSMutableData dataWithBytes:&run length:1];
    [d appendData:bytes];
    [d appendBytes:end length:sizeof end];
    return d;
}

// MARK: - Logon arithmetic, done here with CommonCrypto and plain integers rather than
// with the OpenSSL calls the client makes, so a mistake on both sides cannot cancel out.

/// VNC's DES key: each byte's bits in reverse order.
static void reverse_bits(const uint8_t in[8], uint8_t out[8]) {
    for (int i = 0; i < 8; i++) {
        uint8_t r = 0;
        for (int bit = 0; bit < 8; bit++)
            if (in[i] & (1u << bit)) r |= (uint8_t)(0x80u >> bit);
        out[i] = r;
    }
}

static NSData *des(CCOperation op, CCOptions options, const uint8_t key[8], const uint8_t *iv,
                   const void *in, size_t n) {
    NSMutableData *out = [NSMutableData dataWithLength:n];
    size_t moved = 0;
    CCCryptorStatus status = CCCrypt(op, kCCAlgorithmDES, options, key, kCCKeySizeDES, iv, in, n,
                                     out.mutableBytes, n, &moved);
    return status == kCCSuccess && moved == n ? out : nil;
}

/// The answer a server expects to its challenge (RFC 6143, 7.2.2): the challenge encrypted
/// with DES, keyed by the password cut or padded to eight bytes.
static NSData *vnc_response(const char *password, const uint8_t challenge[16]) {
    uint8_t padded[8] = { 0 }, key[8];
    memcpy(padded, password, MIN(strlen(password), (size_t)8));
    reverse_bits(padded, key);
    return des(kCCEncrypt, kCCOptionECBMode, key, NULL, challenge, 16);
}

static uint64_t mulmod64(uint64_t a, uint64_t b, uint64_t m) {
    return (uint64_t)(((__uint128_t)a * b) % m);
}

static uint64_t powmod64(uint64_t base, uint64_t e, uint64_t m) {
    uint64_t r = 1 % m;
    base %= m;
    for (; e; e >>= 1) {
        if (e & 1) r = mulmod64(r, base, m);
        base = mulmod64(base, base, m);
    }
    return r;
}

static void put_be64(uint8_t out[8], uint64_t v) {
    for (int i = 7; i >= 0; i--, v >>= 8) out[i] = (uint8_t)v;
}

static uint64_t get_be64(const uint8_t in[8]) {
    uint64_t v = 0;
    for (int i = 0; i < 8; i++) v = v << 8 | in[i];
    return v;
}

/// UltraVNC MS-Logon II's encryption undone: DES in CBC mode, with the shared key as the
/// IV and the same key, bits reversed, as the DES key.
static NSData *mslogon_decrypt(const uint8_t key[8], const uint8_t *in, size_t n) {
    uint8_t desKey[8];
    reverse_bits(key, desKey);
    return des(kCCDecrypt, 0, desKey, key, in, n);
}

/// Apple Remote Desktop's logon (security type 30), the server's half: Diffie-Hellman on
/// the 1024-bit group of RFC 2409, the shared secret's MD5 as an AES-128 key, the account
/// sent as 128 bytes encrypted with it in ECB mode.
typedef struct {
    BIGNUM *prime;
    BIGNUM *secret;
} ARDKeys;

static bool ard_send_keys(FakeVNC *s, ARDKeys *k) {
    BN_CTX *ctx = BN_CTX_new();
    BIGNUM *g = BN_new(), *pub = BN_new();
    k->prime = BN_get_rfc2409_prime_1024(NULL);
    k->secret = BN_new();
    uint8_t msg[4 + 256] = { 0, 2, 0, 128 };   // generator 2, keys 128 bytes long
    bool ok = ctx && g && pub && k->prime && k->secret && BN_set_word(g, 2) &&
              BN_rand(k->secret, 512, BN_RAND_TOP_ONE, BN_RAND_BOTTOM_ANY) &&
              BN_mod_exp(pub, g, k->secret, k->prime, ctx) &&
              BN_bn2binpad(k->prime, msg + 4, 128) == 128 && BN_bn2binpad(pub, msg + 132, 128) == 128 &&
              fakevnc_send(s, msg, sizeof msg);
    BN_free(g);
    BN_free(pub);
    BN_CTX_free(ctx);
    return ok;
}

static bool ard_read_account(FakeVNC *s, const ARDKeys *k, NSString **user, NSString **password) {
    uint8_t cipher[128], theirs[128], shared[128], key[CC_MD5_DIGEST_LENGTH], plain[128];
    if (!fakevnc_recv(s, cipher, sizeof cipher) || !fakevnc_recv(s, theirs, sizeof theirs)) return false;
    BN_CTX *ctx = BN_CTX_new();
    BIGNUM *pub = BN_bin2bn(theirs, sizeof theirs, NULL), *z = BN_new();
    bool ok = ctx && pub && z && BN_mod_exp(z, pub, k->secret, k->prime, ctx) &&
              BN_bn2binpad(z, shared, sizeof shared) == (int)sizeof shared;
    BN_free(pub);
    BN_free(z);
    BN_CTX_free(ctx);
    if (!ok) return false;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5(shared, sizeof shared, key);   // the logon is built on MD5; nothing to choose here
#pragma clang diagnostic pop
    size_t moved = 0;
    if (CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionECBMode, key, kCCKeySizeAES128, NULL,
                cipher, sizeof cipher, plain, sizeof plain, &moved) != kCCSuccess || moved != sizeof plain)
        return false;
    *user = c_field(plain, 64);
    *password = c_field(plain + 64, 64);
    return true;
}

static void ard_free(ARDKeys *k) {
    BN_free(k->prime);
    BN_clear_free(k->secret);
}

/// The security types of RFB and of VeNCrypt these tests use.
enum {
    VNC_AUTH = 2, TLS_AUTH = 18, VENCRYPT = 19, APPLE = 30, MSLOGON2 = 113,
    TLS_VNC = 258, TLS_PLAIN = 259, X509_VNC = 261, X509_PLAIN = 262,
};

static const uint8_t kChallenge[16] = { 0x6b, 0x0e, 0x91, 0x2a, 0xc4, 0x57, 0x13, 0xfe,
                                        0x80, 0x3d, 0x22, 0x9c, 0x41, 0xa7, 0x05, 0xd8 };

/// A server that takes only the logon `type`, for VeNCrypt of this `kind`: its part of it, up
/// to where the client would send what it makes from the password.
static bool ask_for_logon(FakeVNC *s, uint8_t type, uint32_t kind) {
    char version[13];
    uint8_t chosen = 0;
    if (!fakevnc_version(s, "RFB 003.008\n", version)) return false;
    if (!fakevnc_offer(s, &type, 1, &chosen) || chosen != type) return false;
    switch (type) {
    case VENCRYPT: {
        uint32_t picked = 0;
        if (!fakevnc_vencrypt(s, &kind, 1, &picked) || picked != kind) return false;
        return kind == TLS_PLAIN || kind == X509_PLAIN || fakevnc_send(s, kChallenge, 16);
    }
    case TLS_AUTH: {
        const uint8_t inside[] = { VNC_AUTH };
        return fakevnc_start_tls(s, false) && fakevnc_offer(s, inside, 1, &chosen) && chosen == VNC_AUTH &&
               fakevnc_send(s, kChallenge, 16);
    }
    case APPLE: {
        ARDKeys keys = { 0 };
        bool sent = ard_send_keys(s, &keys);
        ard_free(&keys);
        return sent;
    }
    case MSLOGON2: {
        uint8_t numbers[24];
        put_be64(numbers, 5);
        put_be64(numbers + 8, 0xFFFFFFFFFFFFFFC5ull);
        put_be64(numbers + 16, 25);
        return fakevnc_send(s, numbers, sizeof numbers);
    }
    default:
        return fakevnc_send(s, kChallenge, 16);
    }
}

/// VeNCrypt's Plain logons, inside TLS: two lengths, then the user name and the password.
static bool plain_read_account(FakeVNC *s, NSString **user, NSString **password) {
    uint32_t lengths[2];
    uint8_t name[64], pass[64];
    if (!fakevnc_recv(s, lengths, sizeof lengths)) return false;
    uint32_t n = ntohl(lengths[0]), p = ntohl(lengths[1]);
    if (n > sizeof name || p > sizeof pass || !fakevnc_recv(s, name, n) || !fakevnc_recv(s, pass, p)) return false;
    *user = [[NSString alloc] initWithBytes:name length:n encoding:NSUTF8StringEncoding];
    *password = [[NSString alloc] initWithBytes:pass length:p encoding:NSUTF8StringEncoding];
    return true;
}

/// A colour as an 8-bit desktop shows it: the server cuts it to BGR233 (3 bits of red and
/// green, 2 of blue, rounded), and the engine widens each back to 0-255.
static uint32_t bgr233_round_trip(uint32_t rgb) {
    uint32_t r = (((rgb >> 16) & 0xFF) * 7 + 127) / 255;
    uint32_t g = (((rgb >> 8) & 0xFF) * 7 + 127) / 255;
    uint32_t b = ((rgb & 0xFF) * 3 + 127) / 255;
    return (r * 255 / 7) << 16 | (g * 255 / 7) << 8 | (b * 255 / 3);
}

// MARK: - Tests

@interface VNCEngineTests : XCTestCase
@end

@implementation VNCEngineTests {
    VNCEvents *_events;
    Scenario _scenario;
    FakeVNC *_server;
    VNCCore *_core;
}

- (void)setUp {
    [super setUp];
    _events = [VNCEvents new];
}

- (void)tearDown {
    if (_core) {
        vnccore_stop(_core);
        if ([self waitForEnd:10]) {
            usleep(50000);
            [_events->lock lock];
            int ended = _events->ended;
            [_events->lock unlock];
            XCTAssertEqual(ended, 1, @"onDisconnected must come exactly once");
            vnccore_free(_core);
        } else {
            XCTFail(@"The connection never ended; its core is left allocated.");
        }
        _core = NULL;
    }
    if (_server) {
        fakevnc_free(_server);
        _server = NULL;
    }
    _scenario = nil;
    [super tearDown];
}

- (void)serve:(Scenario)scenario {
    _scenario = [scenario copy];
    _server = fakevnc_start(run_scenario, (__bridge void *)_scenario);
    XCTAssert(_server != NULL, @"The test server did not start");
}

- (void)connect:(void (^)(VNCCoreConfig *cfg))adjust {
    VNCCoreConfig cfg = {
        .host = "127.0.0.1",
        .port = _server ? fakevnc_port(_server) : 5900,
        .username = "",
        .password = "",
        .encodings = kEncodings,
        .eightBitColor = false,
        .auth = VNCCORE_AUTH_VNC,
        .trustAnchorsFile = NULL,
    };
    if (adjust) adjust(&cfg);
    VNCCoreCallbacks cb = { vnc_connected, vnc_image, vnc_cursor, vnc_clipboard, vnc_ended,
                            _events->reply == NOBODY_TO_ASK ? NULL : vnc_logon };
    _core = vnccore_create(&cfg, cb, (__bridge void *)_events);
    XCTAssert(_core != NULL);
    _events->core = _core;
    vnccore_start(_core);
}

/// Polled, for the reason given at take().
- (BOOL)waitUntil:(BOOL (^)(VNCEvents *e))condition seconds:(double)seconds {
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

/// Until the session is up or the connection has ended; YES = up.
- (BOOL)waitForConnected {
    [self waitUntil:^BOOL(VNCEvents *e) { return e->connected > 0 || e->ended > 0; } seconds:20];
    [_events->lock lock];
    BOOL up = _events->connected > 0;
    NSString *why = _events->reasonKey, *error = _events->error;
    [_events->lock unlock];
    if (!up) NSLog(@"Not connected: %@ (%@)", why, error);
    return up;
}

- (BOOL)waitForEnd:(double)seconds {
    return [self waitUntil:^BOOL(VNCEvents *e) { return e->ended > 0; } seconds:seconds];
}

/// The connection ends without the user asking, for `reasonKey`.
- (void)expectEnd:(NSString *)reasonKey errorContaining:(NSString *)text {
    XCTAssertTrue([self waitForEnd:20], @"the connection did not end");
    XCTAssertEqualObjects(_events->reasonKey, reasonKey, @"error: %@", _events->error);
    if (text) XCTAssertTrue([_events->error containsString:text], @"error: %@", _events->error);
}

/// The engine asked once whether the server may have the password, and said this about it.
- (void)expectAskedVerified:(BOOL)verified passwordSent:(BOOL)sent {
    XCTAssertEqual(_events->asked, 1);
    XCTAssertEqual(_events->askedVerified, verified);
    XCTAssertEqual(_events->askedPasswordSent, sent);
}

/// Closes the session as the user's close does, and checks it ended as one.
- (void)closeCleanly {
    vnccore_stop(_core);
    XCTAssertTrue([self waitForEnd:10]);
    XCTAssertNil(_events->error);
    XCTAssertNil(_events->reasonKey);
}

// MARK: Logons

- (void)testNoLogonShowsTheDesktop {
    enum { W = 64, H = 48 };
    static uint32_t pattern[W * H];
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            pattern[y * W + x] = (uint32_t)(x * 4) << 16 | (uint32_t)(y * 5) << 8 | 0x80;
    __block NSString *clientVersion;
    __block uint8_t shared = 0;
    __block FakeVNCMessage format, encodings, request;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0;
        const uint8_t none[] = { 1 };
        if (!fakevnc_version(s, "RFB 003.008\n", version)) return;
        clientVersion = @(version);
        if (!fakevnc_offer(s, none, 1, &chosen) || chosen != 1) return;
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, W, H, "Test desktop", &shared)) return;
        if (!fakevnc_next(s, &format) || !fakevnc_next(s, &encodings) || !fakevnc_next(s, &request)) return;
        if (!fakevnc_send_raw(s, 0, 0, W, H, pattern)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return picture_is(e, W, H, pattern); } seconds:10],
                  @"The desktop never showed what the server sent");
    XCTAssertEqual(_events->width, W);
    XCTAssertEqual(_events->height, H);
    XCTAssertEqualObjects(_events->desktopName, @"Test desktop");
    XCTAssertFalse(_events->serverIsMac);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));

    XCTAssertEqualObjects(clientVersion, @"RFB 003.008\n");
    XCTAssertEqual((int)shared, 1);
    XCTAssertEqual(format.type, FAKEVNC_SET_PIXEL_FORMAT);
    XCTAssertEqual((int)format.format.bitsPerPixel, 32);
    XCTAssertEqual((int)format.format.depth, 24);
    XCTAssertEqual((int)format.format.bigEndian, 0);
    XCTAssertEqual((int)format.format.trueColour, 1);
    XCTAssertEqual((int)format.format.redMax, 255);
    XCTAssertEqual((int)format.format.greenMax, 255);
    XCTAssertEqual((int)format.format.blueMax, 255);
    // B G R X in memory: what the display takes without converting.
    XCTAssertEqual((int)format.format.redShift, 16);
    XCTAssertEqual((int)format.format.greenShift, 8);
    XCTAssertEqual((int)format.format.blueShift, 0);
    XCTAssertEqual(encodings.type, FAKEVNC_SET_ENCODINGS);
    XCTAssertGreaterThan(encodings.encodingCount, 2);
    XCTAssertEqual(encodings.encodings[0], 5, @"the chosen encoding first (Hextile)");
    XCTAssertEqual(encodings.encodings[1], 1, @"CopyRect next");
    XCTAssertTrue(has_encoding(&encodings, -239), @"the pointer's shape is asked for (RichCursor)");
    XCTAssertEqual(request.type, FAKEVNC_UPDATE_REQUEST);
    XCTAssertFalse(request.incremental, @"the first picture is asked for whole");
    XCTAssertEqual((int)request.x, 0);
    XCTAssertEqual((int)request.y, 0);
    XCTAssertEqual((int)request.w, W);
    XCTAssertEqual((int)request.h, H);
}

- (void)testPasswordAnswersTheChallengeWithDES {
    static const uint8_t challenge[16] = { 0x6b, 0x0e, 0x91, 0x2a, 0xc4, 0x57, 0x13, 0xfe,
                                           0x80, 0x3d, 0x22, 0x9c, 0x41, 0xa7, 0x05, 0xd8 };
    __block uint8_t chosen = 0;
    __block NSData *response;
    [self serve:^(FakeVNC *s) {
        char version[13];
        const uint8_t types[] = { 2 };
        uint8_t got[16];
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        if (!fakevnc_send(s, challenge, 16) || !fakevnc_recv(s, got, 16)) return;
        response = [NSData dataWithBytes:got length:16];
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "Password", NULL)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:^(VNCCoreConfig *cfg) { cfg->password = "secret12345"; }];
    XCTAssertTrue([self waitForConnected]);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual((int)chosen, 2);
    XCTAssertNotNil(response);
    // Only the first eight characters count, as with every VNC server.
    XCTAssertEqualObjects(response, vnc_response("secret12", challenge));
    [self expectAskedVerified:NO passwordSent:NO];
}

- (void)testOldServerWithPassword {
    static const uint8_t challenge[16] = { 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef,
                                           0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10 };
    __block NSString *clientVersion;
    __block NSData *response;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint32_t type = htonl(2);   // RFB 3.3: the server names the logon itself
        uint8_t got[16];
        if (!fakevnc_version(s, "RFB 003.003\n", version)) return;
        clientVersion = @(version);
        if (!fakevnc_send(s, &type, 4) || !fakevnc_send(s, challenge, 16) || !fakevnc_recv(s, got, 16)) return;
        response = [NSData dataWithBytes:got length:16];
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "Old", NULL)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:^(VNCCoreConfig *cfg) { cfg->password = "oldpass"; }];
    XCTAssertTrue([self waitForConnected]);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqualObjects(clientVersion, @"RFB 003.003\n");
    XCTAssertEqualObjects(response, vnc_response("oldpass", challenge));
}

- (void)testWrongPasswordShowsTheServersReason {
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0, got[16];
        const uint8_t types[] = { 2 }, challenge[16] = { 0 };
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        if (!fakevnc_send(s, challenge, 16) || !fakevnc_recv(s, got, 16)) return;
        fakevnc_security_result(s, false, "Authentication failed for this desktop");
        fakevnc_wait_for_close(s, 10);
    }];
    [self connect:^(VNCCoreConfig *cfg) { cfg->password = "wrong"; }];
    [self expectEnd:@"VNC.Reason.LogonFailed" errorContaining:@"Authentication failed for this desktop"];
    XCTAssertEqual(_events->connected, 0);
}

- (void)testMissingPasswordAnswersNothing {
    __block long sentAfterChallenge = -2;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0;
        const uint8_t types[] = { 2 }, challenge[16] = { 0 };
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        if (!fakevnc_send(s, challenge, 16)) return;
        sentAfterChallenge = fakevnc_wait_for_close(s, 10);
    }];
    [self connect:nil];
    [self expectEnd:@"VNC.Reason.NoPassword" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual(sentAfterChallenge, 0L);
}

- (void)testRefusalShowsTheServersReason {
    [self serve:^(FakeVNC *s) {
        char version[13];
        if (!fakevnc_version(s, "RFB 003.008\n", version)) return;
        if (fakevnc_refuse(s, "Too many security failures")) fakevnc_wait_for_close(s, 10);
    }];
    [self connect:nil];
    [self expectEnd:@"VNC.Reason.ServerRefused" errorContaining:@"Too many security failures"];
}

- (void)testWindowsLogonNeedsMSLogonOnTheServer {
    __block BOOL chose = YES;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0;
        const uint8_t types[] = { 2 };
        if (!fakevnc_version(s, "RFB 003.008\n", version)) return;
        chose = fakevnc_offer(s, types, 1, &chosen);
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->auth = VNCCORE_AUTH_WINDOWS;
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    [self expectEnd:@"VNC.Reason.NoCommonLogon" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertFalse(chose, @"a Windows logon must not fall back to the VNC password");
}

- (void)testWindowsLogonPicksMSLogonII {
    __block uint8_t chosen = 0;
    [self serve:^(FakeVNC *s) {
        char version[13];
        const uint8_t types[] = { 2, 113 };
        if (fakevnc_version(s, "RFB 003.008\n", version)) fakevnc_offer(s, types, 2, &chosen);
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->auth = VNCCORE_AUTH_WINDOWS;
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual((int)chosen, 113);
}

/// The whole UltraVNC MS-Logon II exchange, the server's arithmetic done with 64-bit
/// integers. The modulus is the largest 64-bit prime, so sums inside the client's arithmetic
/// go past 64 bits. (LibVNCClient used OpenSSL's Diffie-Hellman here, which OpenSSL 3 refuses
/// for a modulus under 512 bits: the logon failed before the account was sent.)
- (void)testMSLogonIISendsTheAccountEncrypted {
    static const uint64_t gen = 5, mod = 0xFFFFFFFFFFFFFFC5ull, secret = 0x2F6A93C15D7E0B48ull;
    __block NSString *user, *password;
    __block uint64_t clientHalf = 0;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0, numbers[24], pub[8], name[256], pass[64], key[8];
        const uint8_t types[] = { 113 };
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        put_be64(numbers, gen);
        put_be64(numbers + 8, mod);
        put_be64(numbers + 16, powmod64(gen, secret, mod));
        if (!fakevnc_send(s, numbers, sizeof numbers)) return;
        if (!fakevnc_recv(s, pub, 8) || !fakevnc_recv(s, name, sizeof name) || !fakevnc_recv(s, pass, sizeof pass))
            return;
        clientHalf = get_be64(pub);
        put_be64(key, powmod64(get_be64(pub), secret, mod));
        NSData *n = mslogon_decrypt(key, name, sizeof name), *p = mslogon_decrypt(key, pass, sizeof pass);
        user = n ? c_field(n.bytes, n.length) : nil;
        password = p ? c_field(p.bytes, p.length) : nil;
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "UltraVNC", NULL)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->auth = VNCCORE_AUTH_WINDOWS;
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    BOOL up = [self waitForConnected];
    XCTAssertTrue(up, @"MS-Logon II did not log on: %@ (%@)", _events->reasonKey, _events->error);
    if (up) [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqualObjects(user, @"tester");
    XCTAssertEqualObjects(password, @"pa55word");
    XCTAssertGreaterThan(clientHalf, 1ull, @"the client's secret exponent came out as 0");
    XCTAssertLessThan(clientHalf, mod);
    [self expectAskedVerified:NO passwordSent:YES];
}

/// The first MS-Logon, which a server that speaks RFB 3.3 can name by itself. Its key used to be
/// made from the time of day, which is no secret: whoever saw the logon could make it again and
/// read the account.
- (void)testOldMSLogonDoesNotMakeItsKeyFromTheTime {
    const uint64_t gen = 5, mod = 0xFFFFFFFFFFFFFFC5ull, secret = 0x0123456789ABCDEFull;
    __block uint64_t clientPublic = 0;
    __block NSString *user, *password;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint32_t type = htonl(0xFFFFFFFA);
        uint8_t numbers[24], pub[8], name[256], pass[64], key[8];
        if (!fakevnc_version(s, "RFB 003.003\n", version) || !fakevnc_send(s, &type, 4)) return;
        put_be64(numbers, gen);
        put_be64(numbers + 8, mod);
        put_be64(numbers + 16, powmod64(gen, secret, mod));
        if (!fakevnc_send(s, numbers, sizeof numbers) || !fakevnc_recv(s, pub, 8) ||
            !fakevnc_recv(s, name, sizeof name) || !fakevnc_recv(s, pass, sizeof pass))
            return;
        clientPublic = get_be64(pub);
        put_be64(key, powmod64(clientPublic, secret, mod));
        NSData *n = mslogon_decrypt(key, name, sizeof name), *p = mslogon_decrypt(key, pass, sizeof pass);
        user = n ? c_field(n.bytes, n.length) : nil;
        password = p ? c_field(p.bytes, p.length) : nil;
        if (fakevnc_security_result(s, true, NULL) && fakevnc_init(s, 32, 32, "Old Windows", NULL))
            fakevnc_wait_for_close(s, 30);
    }];
    const time_t before = time(NULL);
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->auth = VNCCORE_AUTH_WINDOWS;
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertTrue([self waitForConnected]);
    const time_t after = time(NULL);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqualObjects(user, @"tester");
    XCTAssertEqualObjects(password, @"pa55word");
    for (time_t t = before; t <= after; t++) {
        srand((unsigned)t);
        const uint64_t high = (uint64_t)rand() << 32, guess = high | (uint64_t)rand();
        XCTAssertNotEqual(powmod64(gen, guess, mod), clientPublic, @"the key is the one of %ld", (long)t);
    }
}

/// A modulus of 0 or 1 makes the exchange meaningless (0 would divide by zero): the client
/// stops there, before the account goes out.
- (void)testMSLogonIIRefusesAModulusBelowTwo {
    __block BOOL sentAccount = NO;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0, numbers[24] = { 0 }, pub[8];
        const uint8_t types[] = { 113 };
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        put_be64(numbers, 5);   // the modulus (bytes 8-15) stays 0
        put_be64(numbers + 16, 3);
        if (!fakevnc_send(s, numbers, sizeof numbers)) return;
        sentAccount = fakevnc_recv(s, pub, 8);
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->auth = VNCCORE_AUTH_WINDOWS;
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertTrue([self waitForEnd:10]);
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertFalse(sentAccount);
    XCTAssertEqual(_events->connected, 0);
}

- (void)testMacWithoutAccountNameNeedsOne {
    __block NSString *clientVersion;
    __block BOOL chose = YES;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0;
        const uint8_t types[] = { 30 };
        if (!fakevnc_version(s, "RFB 003.889\n", version)) return;
        clientVersion = @(version);
        chose = fakevnc_offer(s, types, 1, &chosen);
    }];
    [self connect:^(VNCCoreConfig *cfg) { cfg->password = "s3cret"; }];
    [self expectEnd:@"VNC.Reason.MacNeedsUser" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    // Apple's 3.889 is answered with the newest version LibVNCClient speaks.
    XCTAssertEqualObjects(clientVersion, @"RFB 003.008\n");
    XCTAssertFalse(chose);
}

- (void)testAppleLogonSendsTheAccountEncrypted {
    __block NSString *user, *password;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0;
        const uint8_t types[] = { 30 };
        // Version 3.8, so that only the logon can tell the engine the server is a Mac.
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        if (chosen != 30) return;
        ARDKeys keys = { 0 };
        NSString *u = nil, *p = nil;
        bool ok = ard_send_keys(s, &keys) && ard_read_account(s, &keys, &u, &p);
        ard_free(&keys);
        if (!ok) return;
        user = u;
        password = p;
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "Mac", NULL)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "admin";
        cfg->password = "s3cret";
    }];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertTrue(_events->serverIsMac);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqualObjects(user, @"admin");
    XCTAssertEqualObjects(password, @"s3cret");
    [self expectAskedVerified:NO passwordSent:YES];
}

- (void)testAppleLogonWithoutPasswordAnswersNothing {
    __block long sentAfterKeys = -2;
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0;
        const uint8_t types[] = { 30 };
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        ARDKeys keys = { 0 };
        if (ard_send_keys(s, &keys)) sentAfterKeys = fakevnc_wait_for_close(s, 10);
        ard_free(&keys);
    }];
    [self connect:^(VNCCoreConfig *cfg) { cfg->username = "admin"; }];
    [self expectEnd:@"VNC.Reason.NoPassword" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual(sentAfterKeys, 0L);
    XCTAssertEqual(_events->asked, 0, @"there is no password to ask about");
}

- (void)testMacIsToldFromItsProtocolVersion {
    [self serve:^(FakeVNC *s) {
        if (open_session(s, "RFB 003.889\n", 32, 32, "Mac", NULL, NULL, NULL)) fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertTrue(_events->serverIsMac);
    [self closeCleanly];
}

- (void)testVeNCryptWithoutTLSKeepsTheAccount {
    __block uint8_t chosen = 0;
    __block uint32_t subtype = 0;
    __block long sentAfter = -2;
    [self serve:^(FakeVNC *s) {
        char version[13];
        const uint8_t types[] = { 19 }, vencrypt[2] = { 0, 2 }, accepted = 0, count = 1;
        uint8_t echo[2];
        uint32_t plain = htonl(256), picked = 0;
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        if (!fakevnc_send(s, vencrypt, 2) || !fakevnc_recv(s, echo, 2) || !fakevnc_send(s, &accepted, 1)) return;
        if (!fakevnc_send(s, &count, 1) || !fakevnc_send(s, &plain, 4) || !fakevnc_recv(s, &picked, 4)) return;
        subtype = ntohl(picked);
        sentAfter = fakevnc_wait_for_close(s, 10);
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "user";
        cfg->password = "pa55word";
    }];
    [self expectEnd:@"VNC.Reason.PlainRefused" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual((int)chosen, 19);
    XCTAssertEqual(subtype, 256u, @"VeNCrypt Plain, the account in clear text");
    XCTAssertEqual(sentAfter, 0L, @"the account must not go out unencrypted");
    XCTAssertEqual(_events->asked, 0, @"never, whatever the answer would be");
}

// MARK: Whether the server may have the password

/// The file a connection finds the trusted certificates in, with the test servers' in it, or
/// with another one.
- (NSString *)anchorsWithTheServers:(BOOL)theirs {
    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"pem"]];
    XCTAssertTrue(fakevnc_write_certificate(file.fileSystemRepresentation, theirs));
    [self addTeardownBlock:^{ [NSFileManager.defaultManager removeItemAtPath:file error:NULL]; }];
    return file;
}

/// A whole session with a server that takes only this logon, inside TLS.
- (void)logOnTo:(uint8_t)type kind:(uint32_t)kind trusting:(NSString *)anchors {
    BOOL plain = kind == TLS_PLAIN || kind == X509_PLAIN;
    __block NSString *user, *password;
    __block NSData *response;
    [self serve:^(FakeVNC *s) {
        if (!ask_for_logon(s, type, kind)) return;
        if (plain) {
            NSString *u = nil, *p = nil;
            if (!plain_read_account(s, &u, &p)) return;
            user = u;
            password = p;
        } else {
            uint8_t got[16];
            if (!fakevnc_recv(s, got, 16)) return;
            response = [NSData dataWithBytes:got length:16];
        }
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "TLS", NULL)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
        cfg->trustAnchorsFile = anchors.fileSystemRepresentation;
    }];
    BOOL up = [self waitForConnected];
    XCTAssertTrue(up, @"%@ (%@)", _events->reasonKey, _events->error);
    if (up) [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    if (plain) {
        XCTAssertEqualObjects(user, @"tester");
        XCTAssertEqualObjects(password, @"pa55word");
    } else {
        XCTAssertEqualObjects(response, vnc_response("pa55word", kChallenge));
    }
}

/// TLS keeps others from reading along. Without a certificate it says nothing about who is at
/// the other end.
- (void)testTLSWithoutACertificateProvesNothing {
    [self logOnTo:VENCRYPT kind:TLS_PLAIN trusting:nil];
    [self expectAskedVerified:NO passwordSent:YES];
}

- (void)testVNCPasswordInsideTLSWithoutACertificate {
    [self logOnTo:VENCRYPT kind:TLS_VNC trusting:nil];
    [self expectAskedVerified:NO passwordSent:NO];
}

/// The older TLS security type, which never has a certificate.
- (void)testVNCPasswordInsideTheOlderTLS {
    [self logOnTo:TLS_AUTH kind:0 trusting:nil];
    [self expectAskedVerified:NO passwordSent:NO];
}

- (void)testATrustedCertificateProvesTheServer {
    [self logOnTo:VENCRYPT kind:X509_PLAIN trusting:[self anchorsWithTheServers:YES]];
    [self expectAskedVerified:YES passwordSent:YES];
}

- (void)testATrustedCertificateProvesTheServerForAVNCPasswordToo {
    [self logOnTo:VENCRYPT kind:X509_VNC trusting:[self anchorsWithTheServers:YES]];
    [self expectAskedVerified:YES passwordSent:NO];
}

/// A certificate that does not hold ends the connection: there is nothing left to ask.
- (void)expectNoLogonWithHost:(const char *)host trusting:(NSString *)anchors error:(NSString *)error {
    __block NSString *user, *password;
    [self serve:^(FakeVNC *s) {
        // With TLS 1.3 the server's side is through before the client has looked.
        NSString *u = nil, *p = nil;
        if (!ask_for_logon(s, VENCRYPT, X509_PLAIN) || !plain_read_account(s, &u, &p)) return;
        user = u;
        password = p;
    }];
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->host = host;
        cfg->username = "tester";
        cfg->password = "pa55word";
        cfg->trustAnchorsFile = anchors.fileSystemRepresentation;
    }];
    [self expectEnd:@"VNC.Reason.TLSFailed" errorContaining:error];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertNil(user);
    XCTAssertNil(password);
    XCTAssertEqual(_events->asked, 0);
}

- (void)testACertificateThatIsNotTrustedIsNotAskedAbout {
    [self expectNoLogonWithHost:"127.0.0.1" trusting:[self anchorsWithTheServers:NO]
                          error:@"Could not verify server certificate"];
}

/// The certificate names 127.0.0.1, and that is not the name the connection has.
- (void)testATrustedCertificateOfAnotherServerIsNotAskedAbout {
    [self expectNoLogonWithHost:"localhost" trusting:[self anchorsWithTheServers:YES]
                          error:@"Could not verify server certificate"];
}

/// Without the list of trusted certificates none can be checked.
- (void)testNoCertificateHoldsWithoutTheTrustedOnes {
    [self expectNoLogonWithHost:"127.0.0.1" trusting:nil error:nil];
}

/// A server that asks for this logon and is not to have the password.
- (void)refuse:(uint8_t)type kind:(uint32_t)kind {
    __block long sentAfter = -2;
    [self serve:^(FakeVNC *s) {
        if (ask_for_logon(s, type, kind)) sentAfter = fakevnc_wait_for_close(s, 10);
    }];
    _events->reply = REPLY_NO;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->auth = type == MSLOGON2 ? VNCCORE_AUTH_WINDOWS : VNCCORE_AUTH_VNC;
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    [self expectEnd:@"VNC.Reason.NotTrusted" errorContaining:nil];
    XCTAssertNil(_events->error, @"the library's own line is about a password it did not get");
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual(sentAfter, 0L, @"nothing made from the password may go out");
    XCTAssertEqual(_events->connected, 0);
}

- (void)testARefusedMacGetsNothing { [self refuse:APPLE kind:0]; }
- (void)testARefusedWindowsLogonGetsNothing { [self refuse:MSLOGON2 kind:0]; }
- (void)testARefusedServerInsideTLSGetsNothing { [self refuse:VENCRYPT kind:TLS_PLAIN]; }
- (void)testARefusedServerGetsNoAnswerToItsChallenge { [self refuse:VNC_AUTH kind:0]; }

/// The account goes out only once the answer is there, however long that takes.
- (void)testTheAccountWaitsForTheAnswer {
    dispatch_semaphore_t received = dispatch_semaphore_create(0);
    __block NSString *user, *password;
    [self serve:^(FakeVNC *s) {
        NSString *u = nil, *p = nil;
        if (!ask_for_logon(s, VENCRYPT, TLS_PLAIN) || !plain_read_account(s, &u, &p)) return;
        user = u;
        password = p;
        dispatch_semaphore_signal(received);
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "Patient", NULL)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    _events->reply = REPLY_LATER;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->asked > 0; } seconds:10]);
    XCTAssertNotEqual(take(received, 0.5), 0, @"the account went out before the answer");
    vnccore_answer_logon(_core, true);
    XCTAssertEqual(take(received, 10), 0);
    XCTAssertTrue([self waitForConnected]);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqualObjects(user, @"tester");
    XCTAssertEqualObjects(password, @"pa55word");
    [self expectAskedVerified:NO passwordSent:YES];
}

/// Only the first answer to the question counts: not one given before it, nor a second one.
- (void)testOnlyTheFirstAnswerCounts {
    dispatch_semaphore_t accepted = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0);
    __block long sentAfter = -2;
    [self serve:^(FakeVNC *s) {
        dispatch_semaphore_signal(accepted);
        if (dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) return;
        if (ask_for_logon(s, APPLE, 0)) sentAfter = fakevnc_wait_for_close(s, 10);
    }];
    _events->reply = REPLY_LATER;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertEqual(take(accepted, 10), 0);
    vnccore_answer_logon(_core, true);
    dispatch_semaphore_signal(go);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->asked > 0; } seconds:10]);
    XCTAssertFalse([self waitForEnd:0.3], @"it is waiting for its answer");
    vnccore_answer_logon(_core, false);
    vnccore_answer_logon(_core, true);
    [self expectEnd:@"VNC.Reason.NotTrusted" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual(sentAfter, 0L);
    vnccore_answer_logon(_core, true);   // the sheet may be answered after the end, too
}

/// The user closes the tab with the question still in it.
- (void)closeDuringTheQuestionAnswering:(BOOL)answering {
    __block long sentAfter = -2;
    [self serve:^(FakeVNC *s) {
        if (ask_for_logon(s, APPLE, 0)) sentAfter = fakevnc_wait_for_close(s, 10);
    }];
    _events->reply = REPLY_LATER;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->asked > 0; } seconds:10]);
    usleep(100000);   // the connection now waits for the answer
    NSDate *asked = [NSDate date];
    vnccore_stop(_core);
    if (answering) vnccore_answer_logon(_core, true);
    XCTAssertTrue([self waitForEnd:5]);
    XCTAssertLessThan(-asked.timeIntervalSinceNow, 2.0, @"closing a tab must not wait for the answer");
    XCTAssertNil(_events->error);
    XCTAssertNil(_events->reasonKey);
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual(sentAfter, 0L);
}

- (void)testClosingWhileTheQuestionWaits { [self closeDuringTheQuestionAnswering:NO]; }
- (void)testAnAnswerThatComesAfterClosing { [self closeDuringTheQuestionAnswering:YES]; }

/// The answer may take longer than the server waits for its client. After a yes the connection is
/// made again, and the account goes to it.
- (void)testAYesThatComesTooLateConnectsAgain {
    dispatch_semaphore_t left = dispatch_semaphore_create(0);
    __block NSString *user, *password;
    [self serve:^(FakeVNC *s) {
        if (!ask_for_logon(s, VENCRYPT, TLS_PLAIN)) return;
        fakevnc_close_client(s);
        dispatch_semaphore_signal(left);
        NSString *u = nil, *p = nil;
        if (!fakevnc_next_client(s, 10) || !ask_for_logon(s, VENCRYPT, TLS_PLAIN) ||
            !plain_read_account(s, &u, &p)) return;
        user = u;
        password = p;
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "Late", NULL)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    _events->reply = REPLY_LATER;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertEqual(take(left, 10), 0);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->asked > 0; } seconds:10]);
    XCTAssertFalse([self waitForEnd:0.3], @"the question stays");
    _events->reply = REPLY_YES;   // the connection made again is asked about too
    vnccore_answer_logon(_core, true);
    XCTAssertTrue([self waitForConnected], @"%@ (%@)", _events->reasonKey, _events->error);
    XCTAssertEqual(_events->asked, 2);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqualObjects(user, @"tester");
    XCTAssertEqualObjects(password, @"pa55word");
}

/// Once more, not for as long as the server hangs up.
- (void)hangUpTwiceDuringTheQuestionOf:(uint8_t)type kind:(uint32_t)kind {
    __block bool third = true;
    [self serve:^(FakeVNC *s) {
        if (!ask_for_logon(s, type, kind)) return;
        fakevnc_close_client(s);
        if (!fakevnc_next_client(s, 10) || !ask_for_logon(s, type, kind)) return;
        fakevnc_close_client(s);
        third = fakevnc_next_client(s, 1);
    }];
    _events->reply = REPLY_LATER;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    for (int n = 1; n <= 2; n++) {
        XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->asked == n; } seconds:10]);
        XCTAssertFalse([self waitForEnd:0.3], @"the question stays");
        vnccore_answer_logon(_core, true);
    }
    [self expectEnd:@"VNC.Reason.ConnectionLost" errorContaining:nil];
    XCTAssertNil(_events->error);
    XCTAssertEqual(_events->connected, 0);
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertFalse(third);
}

- (void)testAMacThatHangsUpDuringTheQuestionTwice { [self hangUpTwiceDuringTheQuestionOf:APPLE kind:0]; }
- (void)testAServerThatEndsTLSDuringTheQuestionTwice {
    [self hangUpTwiceDuringTheQuestionOf:VENCRYPT kind:TLS_PLAIN];
}

/// Without a yes there is nothing to connect again for.
- (void)hangUpDuringTheQuestionThen:(void (^)(void))answer {
    dispatch_semaphore_t left = dispatch_semaphore_create(0);
    __block bool second = true;
    [self serve:^(FakeVNC *s) {
        if (!ask_for_logon(s, APPLE, 0)) return;
        fakevnc_close_client(s);
        dispatch_semaphore_signal(left);
        second = fakevnc_next_client(s, 1);
    }];
    _events->reply = REPLY_LATER;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    XCTAssertEqual(take(left, 10), 0);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->asked > 0; } seconds:10]);
    answer();
    XCTAssertTrue([self waitForEnd:5]);
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertFalse(second);
    XCTAssertEqual(_events->asked, 1);
}

- (void)testANoThatComesTooLateEndsTheConnection {
    [self hangUpDuringTheQuestionThen:^{ vnccore_answer_logon(self->_core, false); }];
    XCTAssertEqualObjects(_events->reasonKey, @"VNC.Reason.NotTrusted");
}

- (void)testClosingATabWhoseServerHasHungUp {
    [self hangUpDuringTheQuestionThen:^{ vnccore_stop(self->_core); }];
    XCTAssertNil(_events->reasonKey);
}

/// Without anyone to ask, the password goes only to a server that has proved who it is.
- (void)testWithNobodyToAskAnUnknownServerGetsNothing {
    __block long sentAfter = -2;
    [self serve:^(FakeVNC *s) {
        if (ask_for_logon(s, APPLE, 0)) sentAfter = fakevnc_wait_for_close(s, 10);
    }];
    _events->reply = NOBODY_TO_ASK;
    [self connect:^(VNCCoreConfig *cfg) {
        cfg->username = "tester";
        cfg->password = "pa55word";
    }];
    [self expectEnd:@"VNC.Reason.NotTrusted" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual(sentAfter, 0L);
}

- (void)testWithNobodyToAskAProvedServerGetsTheAccount {
    _events->reply = NOBODY_TO_ASK;
    [self logOnTo:VENCRYPT kind:X509_PLAIN trusting:[self anchorsWithTheServers:YES]];
}

- (void)testWithNobodyToAskAChallengeIsAnswered {
    _events->reply = NOBODY_TO_ASK;
    [self logOnTo:VENCRYPT kind:TLS_VNC trusting:nil];
}

// MARK: Ways a connection fails or ends

- (void)testWebServerIsNotAVNCServer {
    [self serve:^(FakeVNC *s) {
        const char *reply = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n";
        if (fakevnc_send(s, reply, strlen(reply))) fakevnc_wait_for_close(s, 10);
    }];
    [self connect:nil];
    [self expectEnd:@"VNC.Reason.NotVNC" errorContaining:nil];
}

- (void)testClosedPortIsUnreachable {
    int port = closed_port();
    XCTAssertGreaterThan(port, 0);
    [self connect:^(VNCCoreConfig *cfg) { cfg->port = port; }];
    [self expectEnd:@"VNC.Reason.Unreachable" errorContaining:nil];
    XCTAssertGreaterThan(_events->error.length, 0u);
}

- (void)testUnknownHostIsNotFound {
    // .invalid never resolves (RFC 6761).
    [self connect:^(VNCCoreConfig *cfg) { cfg->host = "no-such-host.invalid"; }];
    [self expectEnd:@"VNC.Reason.HostNotFound" errorContaining:@"getaddrinfo"];
}

- (void)testDesktopTooLargeIsRefused {
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0;
        const uint8_t none[] = { 1 };
        if (fakevnc_version(s, "RFB 003.008\n", version) && fakevnc_offer(s, none, 1, &chosen) &&
            fakevnc_security_result(s, true, NULL) && fakevnc_init(s, 20000, 100, "Huge", NULL))
            fakevnc_wait_for_close(s, 10);
    }];
    [self connect:nil];
    [self expectEnd:@"VNC.Reason.HandshakeFailed" errorContaining:@"20000x100"];
    XCTAssertEqual(_events->connected, 0);
}

- (void)testStopWhileTheServerSaysNothing {
    dispatch_semaphore_t accepted = dispatch_semaphore_create(0);
    [self serve:^(FakeVNC *s) {
        dispatch_semaphore_signal(accepted);
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertEqual(take(accepted, 10), 0);
    usleep(300000);   // the client now waits for the server's version
    NSDate *asked = [NSDate date];
    vnccore_stop(_core);
    XCTAssertTrue([self waitForEnd:5]);
    XCTAssertLessThan(-asked.timeIntervalSinceNow, 2.0, @"closing a tab must not wait for the server");
    XCTAssertNil(_events->error);
    XCTAssertNil(_events->reasonKey);
}

- (void)testServerHangingUpIsConnectionLost {
    [self serve:^(FakeVNC *s) {
        if (open_session(s, "RFB 003.008\n", 32, 32, "Short", NULL, NULL, NULL)) fakevnc_close_client(s);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    [self expectEnd:@"VNC.Reason.ConnectionLost" errorContaining:nil];
}

// MARK: Input, clipboard, pictures

- (void)testKeysAndClicksReachTheServerInOrder {
    NSMutableArray<NSString *> *seen = [NSMutableArray array];
    dispatch_semaphore_t collected = dispatch_semaphore_create(0);
    [self serve:^(FakeVNC *s) {
        FakeVNCMessage m;
        if (!open_session(s, "RFB 003.008\n", 32, 32, "Input", NULL, NULL, NULL)) return;
        while (seen.count < 8 && fakevnc_next(s, &m)) {
            if (m.type == FAKEVNC_KEY)
                [seen addObject:[NSString stringWithFormat:@"key %x %s", m.key, m.down ? "down" : "up"]];
            else if (m.type == FAKEVNC_POINTER)
                [seen addObject:[NSString stringWithFormat:@"pointer %d,%d %d", m.px, m.py, m.mask]];
        }
        dispatch_semaphore_signal(collected);
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    vnccore_key(_core, 0x61, true);      // a
    vnccore_key(_core, 0x61, false);
    vnccore_pointer(_core, 10, 20, 1);   // left button
    vnccore_pointer(_core, 10, 20, 0);
    vnccore_pointer(_core, 10, 20, 8);   // a notch of the wheel, up
    vnccore_pointer(_core, 10, 20, 0);
    vnccore_key(_core, 0xFF0D, true);    // Return
    vnccore_key(_core, 0xFF0D, false);
    XCTAssertEqual(take(collected, 10), 0);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqualObjects(seen, (@[ @"key 61 down", @"key 61 up", @"pointer 10,20 1", @"pointer 10,20 0",
                                    @"pointer 10,20 8", @"pointer 10,20 0", @"key ff0d down", @"key ff0d up" ]));
}

- (void)testMovesWaitingToGoOutAreMerged {
    enum { W = 16, H = 16 };
    NSMutableArray<NSString *> *seen = [NSMutableArray array];
    dispatch_semaphore_t held = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0),
                         collected = dispatch_semaphore_create(0);
    [self serve:^(FakeVNC *s) {
        FakeVNCMessage m;
        if (!open_session(s, "RFB 003.008\n", W, H, "Busy", NULL, NULL, NULL)) return;
        // A picture whose last bytes are held back: the client's thread waits for them inside
        // the update and sends nothing meanwhile.
        const uint8_t head[16] = { 0, 0, 0, 1, 0, 0, 0, 0, 0, W, 0, H, 0, 0, 0, 0 };
        uint8_t pixels[W * H * 4] = { 0 };
        if (!fakevnc_send(s, head, sizeof head) || !fakevnc_send(s, pixels, sizeof pixels - 4)) return;
        dispatch_semaphore_signal(held);
        if (dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) return;
        if (!fakevnc_send(s, pixels, 4)) return;
        while (fakevnc_next(s, &m)) {
            if (m.type != FAKEVNC_POINTER) continue;
            [seen addObject:[NSString stringWithFormat:@"%d,%d %d", m.px, m.py, m.mask]];
            if (m.px == 5) break;
        }
        dispatch_semaphore_signal(collected);
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertEqual(take(held, 10), 0);
    usleep(300000);   // the client's thread is now inside the update
    vnccore_pointer(_core, 1, 1, 0);
    vnccore_pointer(_core, 2, 2, 0);
    vnccore_pointer(_core, 3, 3, 1);
    vnccore_pointer(_core, 4, 4, 1);
    vnccore_pointer(_core, 5, 5, 0);
    dispatch_semaphore_signal(go);
    XCTAssertEqual(take(collected, 10), 0);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    // A move still waiting gives way to the next one with the same buttons; a press and a
    // release are never merged away.
    XCTAssertEqualObjects(seen, (@[ @"2,2 0", @"4,4 1", @"5,5 0" ]));
}

/// A Paste typed after the copying is for the new text, one typed before it for the old.
- (void)testClipboardKeepsItsPlaceAmongTheKeys {
    enum { W = 16, H = 16 };
    NSMutableArray<NSString *> *seen = [NSMutableArray array];
    dispatch_semaphore_t held = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0),
                         collected = dispatch_semaphore_create(0);
    [self serve:^(FakeVNC *s) {
        FakeVNCMessage m;
        if (!open_session(s, "RFB 003.008\n", W, H, "Busy", NULL, NULL, NULL)) return;
        // As above: the client's thread sends nothing while it waits for the last bytes.
        const uint8_t head[16] = { 0, 0, 0, 1, 0, 0, 0, 0, 0, W, 0, H, 0, 0, 0, 0 };
        uint8_t pixels[W * H * 4] = { 0 };
        if (!fakevnc_send(s, head, sizeof head) || !fakevnc_send(s, pixels, sizeof pixels - 4)) return;
        dispatch_semaphore_signal(held);
        if (dispatch_semaphore_wait(go, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) return;
        if (!fakevnc_send(s, pixels, 4)) return;
        while (seen.count < 4 && fakevnc_next(s, &m)) {
            if (m.type == FAKEVNC_KEY) [seen addObject:[NSString stringWithFormat:@"key %x", m.key]];
            else if (m.type == FAKEVNC_CUT_TEXT) [seen addObject:[NSString stringWithFormat:@"text %s", m.text]];
        }
        dispatch_semaphore_signal(collected);
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertEqual(take(held, 10), 0);
    usleep(300000);   // the client's thread is now inside the update
    vnccore_clipboard(_core, "one");
    vnccore_key(_core, 0x61, true);
    vnccore_clipboard(_core, "two");
    vnccore_clipboard(_core, "three");
    vnccore_key(_core, 0x62, true);
    dispatch_semaphore_signal(go);
    XCTAssertEqual(take(collected, 10), 0);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    // A text still waiting gives way to the next one only when nothing was typed in between.
    XCTAssertEqualObjects(seen, (@[ @"text one", @"key 61", @"text three", @"key 62" ]));
}

- (void)testClipboardTravelsAsLatin1 {
    __block NSData *received;
    [self serve:^(FakeVNC *s) {
        FakeVNCMessage m;
        if (!open_session(s, "RFB 003.008\n", 32, 32, "Clipboard", NULL, NULL, NULL)) return;
        if (!fakevnc_next_of_type(s, FAKEVNC_CUT_TEXT, &m)) return;
        received = [NSData dataWithBytes:m.text length:m.textLength];
        static const char latin1[] = "caf\xE9 \xB0" "C";
        if (!fakevnc_send_cut_text(s, latin1, sizeof latin1 - 1)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    // "naïve – 😀": Latin-1 holds the ï, not the dash or the emoji.
    vnccore_clipboard(_core, "na\xC3\xAFve \xE2\x80\x93 \xF0\x9F\x98\x80");
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->clipboard.count > 0; } seconds:10]);
    XCTAssertEqualObjects(_events->clipboard.firstObject, [NSString stringWithUTF8String:"caf\xC3\xA9 \xC2\xB0" "C"]);
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    static const char expected[] = "na\xEFve ? ?";
    XCTAssertEqualObjects(received, [NSData dataWithBytes:expected length:sizeof expected - 1]);
}

// MARK: The diagnostic log
//
// It is asked for in public issues; docs/VNC.md says what is in it.

/// What the log gets while `act` runs, a message each, without the time and the thread.
- (NSArray<NSString *> *)logged:(void (^)(void))act {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:dir
                                          withIntermediateDirectories:YES
                                                           attributes:nil
                                                                error:NULL]);
    rdpprobe_forget_log_names();
    vnccore_set_diagnostic_logging(true, dir.fileSystemRepresentation);
    act();
    vnccore_set_diagnostic_logging(false, NULL);
    // The RDP log is another switch, and another file.
    XCTAssertEqualObjects([NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:NULL],
                          @[ @"mRemoteNXT-VNC.log" ]);
    NSString *log = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"mRemoteNXT-VNC.log"]
                                              encoding:NSUTF8StringEncoding
                                                 error:NULL];
    [NSFileManager.defaultManager removeItemAtPath:dir error:NULL];
    NSMutableArray<NSString *> *messages = [NSMutableArray array];
    for (NSString *line in [log componentsSeparatedByString:@"\n"]) {
        NSRange prefix = [line rangeOfString:@"] "];
        [messages addObject:prefix.length ? [line substringFromIndex:NSMaxRange(prefix)] : line];
    }
    XCTAssertEqualObjects(messages.lastObject, @"");   // what is behind the last newline
    [messages removeLastObject];
    return messages;
}

/// Everything the library writes during a session with a password, keys and the clipboard both
/// ways. An update of the library that writes anything else fails here.
- (void)testTheLogHasNothingPrivateOfASession {
    [self serve:^(FakeVNC *s) {
        char version[13];
        uint8_t chosen = 0, response[16];
        const uint8_t types[] = { 2 }, challenge[16] = { 0 };
        FakeVNCMessage m;
        if (!fakevnc_version(s, "RFB 003.008\n", version) || !fakevnc_offer(s, types, 1, &chosen)) return;
        if (!fakevnc_send(s, challenge, 16) || !fakevnc_recv(s, response, 16)) return;
        if (!fakevnc_security_result(s, true, NULL) || !fakevnc_init(s, 32, 32, "invented-server", NULL)) return;
        if (!fakevnc_next_of_type(s, FAKEVNC_CUT_TEXT, &m)) return;
        static const char copied[] = "copied there";
        if (!fakevnc_send_cut_text(s, copied, sizeof copied - 1)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    NSArray<NSString *> *messages = [self logged:^{
        [self connect:^(VNCCoreConfig *cfg) {
            cfg->username = "invented-user";
            cfg->password = "invented-password";
        }];
        XCTAssertTrue([self waitForConnected]);
        for (const char *c = "typed"; *c; c++) {
            vnccore_key(self->_core, (uint32_t)*c, true);
            vnccore_key(self->_core, (uint32_t)*c, false);
        }
        vnccore_clipboard(self->_core, "copied here");
        XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->clipboard.count > 0; } seconds:10]);
    }];
    [self closeCleanly];   // the library has a line for it, which comes after the log is closed
    XCTAssertEqualObjects(messages, (@[
        @"VNC server supports protocol version 3.8 (viewer 3.8)",
        @"We have 1 security types to read",
        @"0) Received security type 2",
        @"Selecting security type 2 (0/1 in the list)",
        @"Selected Security Scheme 2",
        @"VNC authentication succeeded",
        @"Desktop name \"<server 1>\"",
        @"Connected to VNC server, using protocol version 3.8",
        @"VNC server default format:",
        @"  32 bits per pixel.",
        @"  Least significant byte first in each pixel.",
        @"  TRUE colour: max red 255 green 255 blue 255, shift red 16 green 8 blue 0",
    ]));
}

/// What the log has of a session with a server of that name, which then tells its version and
/// sends what someone typed into its chat.
- (NSArray<NSString *> *)logOfASessionWith:(NSString *)name {
    [self serve:^(FakeVNC *s) {
        if (!open_session(s, "RFB 003.008\n", 32, 32, name.UTF8String, NULL, NULL, NULL)) return;
        static const char version[] = "invented: 1.2.3 (LibVNCServer 0.9.15)", typed[] = "typed there";
        // An update with one rectangle, as wide as the text is long, in the encoding for it.
        const uint8_t update[] = { 0, 0, 0, 1, 0, 0, 0, 0, 0, sizeof version - 1, 0, 0, 0xFF, 0xFE, 0x00, 0x03 };
        const uint8_t chat[] = { 11, 0, 0, 0, 0, 0, 0, sizeof typed - 1 };
        if (!fakevnc_send(s, update, sizeof update) || !fakevnc_send(s, version, sizeof version - 1) ||
            !fakevnc_send(s, chat, sizeof chat) || !fakevnc_send(s, typed, sizeof typed - 1) ||
            !fakevnc_send_cut_text(s, "read", 4)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    NSArray<NSString *> *messages = [self logged:^{
        [self connect:nil];
        XCTAssertTrue([self waitForConnected]);
        XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->clipboard.count > 0; } seconds:10]);
    }];
    XCTAssertEqualObjects(_events->desktopName, name);   // the app gets it whole either way
    [self closeCleanly];
    XCTAssertTrue([messages containsObject:@"Connected to Server \"invented: 1.2.3 (LibVNCServer 0.9.15)\""], @"%@", messages);
    XCTAssertTrue([messages containsObject:@"Received TextChat \"<hidden>\""], @"%@", messages);
    return messages;
}

/// UltraVNC's name for itself has the addresses of the computer, one on a line.
- (void)testTheLogHidesALongNameOverSeveralLines {
    NSMutableString *name = [NSMutableString stringWithString:@"invented ( "];
    for (int i = 1; i <= 200; i++) [name appendFormat:@"10.0.0.%d\n", i];
    [name appendString:@") - service mode"];
    NSArray<NSString *> *messages = [self logOfASessionWith:name];
    XCTAssertTrue([messages containsObject:@"Desktop name \"<server 1>\""], @"%@", messages);
    XCTAssertFalse([[messages componentsJoinedByString:@"\n"] containsString:@"10.0.0."], @"%@", messages);
}

- (void)testTheLogHasTheWholeNameWhenItIsNotHidden {
    logprivacy_set_hidden(LOGPRIVACY_VNC, false, true);
    [self addTeardownBlock:^{ logprivacy_set_hidden(LOGPRIVACY_VNC, true, true); }];
    NSString *name = [@"" stringByPaddingToLength:2000 withString:@"invented " startingAtIndex:0];
    NSArray<NSString *> *messages = [self logOfASessionWith:name];
    NSString *whole = [NSString stringWithFormat:@"Desktop name \"%@\"", name];
    XCTAssertTrue([messages containsObject:whole], @"%@", messages);
}

/// The tab shows the server's reason as it came; the log, without the address in it.
- (void)testTheLogHidesTheAddressInTheReasonOfARefusal {
    [self serve:^(FakeVNC *s) {
        char version[13];
        if (!fakevnc_version(s, "RFB 003.008\n", version)) return;
        if (fakevnc_refuse(s, "Too many attempts from 10.0.0.5")) fakevnc_wait_for_close(s, 10);
    }];
    NSArray<NSString *> *messages = [self logged:^{
        [self connect:nil];
        [self expectEnd:@"VNC.Reason.ServerRefused" errorContaining:@"Too many attempts from 10.0.0.5"];
    }];
    XCTAssertTrue([messages containsObject:@"VNC connection failed: Too many attempts from <private IPv4 1>"], @"%@", messages);
}

- (void)testTheLogSaysThatThePasswordDidNotGoOut {
    NSArray<NSString *> *messages = [self logged:^{ [self refuse:APPLE kind:0]; }];
    XCTAssertTrue([messages containsObject:@"The password was not sent: the server has not proved who it is"],
                  @"%@", messages);
    NSString *log = [messages componentsJoinedByString:@"\n"];
    XCTAssertFalse([log containsString:@"tester"] || [log containsString:@"pa55word"], @"%@", messages);
}

- (void)testEightBitColourIsShownThroughTheBGR233Table {
    enum { W = 4, H = 2 };
    static const uint32_t colours[W * H] = { 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF,
                                             0x000000, 0x808080, 0x123456, 0xFFFF00 };
    static uint32_t shown[W * H];
    for (int i = 0; i < W * H; i++) shown[i] = bgr233_round_trip(colours[i]);
    __block FakeVNCMessage format;
    [self serve:^(FakeVNC *s) {
        if (!open_session(s, "RFB 003.008\n", W, H, "Eight", &format, NULL, NULL)) return;
        if (!fakevnc_send_raw(s, 0, 0, W, H, colours)) return;
        fakevnc_wait_for_close(s, 30);
    }];
    [self connect:^(VNCCoreConfig *cfg) { cfg->eightBitColor = true; }];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return picture_is(e, W, H, shown); } seconds:10],
                  @"8-bit pixels were not widened back as BGR233");
    [self closeCleanly];
    XCTAssertTrue(fakevnc_wait(_server, 10));
    XCTAssertEqual((int)format.format.bitsPerPixel, 8);
    XCTAssertEqual((int)format.format.trueColour, 1);
    XCTAssertEqual((int)format.format.redMax, 7);
    XCTAssertEqual((int)format.format.greenMax, 7);
    XCTAssertEqual((int)format.format.blueMax, 3);
    XCTAssertEqual((int)format.format.redShift, 0);
    XCTAssertEqual((int)format.format.greenShift, 3);
    XCTAssertEqual((int)format.format.blueShift, 6);
}

- (void)testPointerShapeArrivesPremultipliedWithItsHotSpot {
    static const uint32_t shape[6] = { 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF, 0x000000, 0x808080 };
    static const uint8_t mask[2] = { 0xA0, 0x40 };   // row 0: pixels 0 and 2; row 1: pixel 1
    [self serve:^(FakeVNC *s) {
        if (!open_session(s, "RFB 003.008\n", 32, 32, "Cursor", NULL, NULL, NULL)) return;
        if (fakevnc_send_cursor(s, 1, 1, 3, 2, shape, mask)) fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return e->cursor != nil; } seconds:10]);
    static const uint8_t expected[24] = {
        0x00, 0x00, 0xFF, 0xFF,   0, 0, 0, 0,   0xFF, 0x00, 0x00, 0xFF,
        0, 0, 0, 0,   0x00, 0x00, 0x00, 0xFF,   0, 0, 0, 0,
    };
    [_events->lock lock];
    XCTAssertEqual(_events->cursorWidth, 3);
    XCTAssertEqual(_events->cursorHeight, 2);
    XCTAssertEqual(_events->hotX, 1);
    XCTAssertEqual(_events->hotY, 1);
    XCTAssertEqualObjects(_events->cursor, [NSData dataWithBytes:expected length:sizeof expected]);
    [_events->lock unlock];
    [self closeCleanly];
}

// MARK: Rectangles that do not add up

// What is in a rectangle is up to the server, and one that asks for no password sends it to
// whoever connects. Each of these is wrong in a way that had the library write or read past its
// memory, so a test that crashes is one that fails. A right rectangle of the same kind is drawn
// first: what gets refused is the number that is wrong, not the encoding.

/// The server draws with `right`, which has to come out as `rgb` (w*h), then sends `wrong`; the
/// engine must end the session over it.
- (void)expectTheEndAfter:(bool (^)(FakeVNC *s))wrong
                  drawing:(bool (^)(FakeVNC *s))right
                       as:(const uint32_t *)rgb width:(int)w height:(int)h {
    dispatch_semaphore_t drawn = dispatch_semaphore_create(0);
    __block long left = -1;
    [self serve:^(FakeVNC *s) {
        if (!open_session(s, "RFB 003.008\n", w, h, "Rectangles", NULL, NULL, NULL)) return;
        if (!right(s) || take(drawn, 20) != 0) return;
        wrong(s);     // the client may be gone before all of it is out
        left = fakevnc_wait_for_close(s, 10);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return picture_is(e, w, h, rgb); } seconds:10],
                  @"the right rectangle was not drawn");
    dispatch_semaphore_signal(drawn);
    [self expectEnd:@"VNC.Reason.ConnectionLost" errorContaining:nil];
    XCTAssertTrue(fakevnc_wait(_server, 20));
    XCTAssertGreaterThanOrEqual(left, 0, @"the engine kept the connection");
}

/// CVE-2026-44988: the gradient filter keeps a row in an array for 2048 pixels.
- (void)testTightGradientWiderThanItsRowsIsRefused {
    enum { W = 4096, H = 2, HALF = 2048 };
    static uint32_t rgb[W * H];
    for (int i = 0; i < W * H; i++) rgb[i] = i % W < HALF ? 0x204060 : 0xA0B0C0;
    // Each pixel is what is left after guessing it from its neighbours: a colour, then nothing.
    bool (^gradient)(FakeVNC *, int, int, int, uint32_t) = ^bool(FakeVNC *s, int x, int w, int h, uint32_t c) {
        NSMutableData *d = [solid(c, 1, true) mutableCopy];
        d.length = (size_t)(w * h) * 3;
        // Not compressed (0xA), with a filter named after it (0x4): the gradient one.
        return begin_rect(s, x, 0, w, h, TIGHT) && send_u8(s, 0xE0) && send_u8(s, 2) &&
               send_tight_length(s, (unsigned)d.length) && send_data(s, d);
    };
    [self expectTheEndAfter:^bool(FakeVNC *s) { return gradient(s, 0, W, 1, 0x204060); }
                    drawing:^bool(FakeVNC *s) {
        return gradient(s, 0, HALF, H, 0x204060) && gradient(s, HALF, HALF, H, 0xA0B0C0);
    } as:rgb width:W height:H];
}

/// CVE-2026-50538: the compressed data holds more rows than the rectangle, which end up below it.
- (void)testTightWithMoreRowsThanTheRectangleIsRefused {
    enum { W = 64, H = 64, ROWS = 400 };
    static uint32_t rgb[W * H];
    for (int i = 0; i < W * H; i++) rgb[i] = 0x336699;
    // 0x01 starts the first of the four streams afresh.
    bool (^rows)(FakeVNC *, int, int, int) = ^bool(FakeVNC *s, int y, int h, int sent) {
        z_stream z = { 0 };
        if (deflateInit(&z, 6) != Z_OK) return false;
        NSData *d = deflated(&z, solid(0x336699, W * sent, true).bytes, (size_t)(W * sent * 3));
        deflateEnd(&z);
        return d && begin_rect(s, 0, y, W, h, TIGHT) && send_u8(s, 0x01) &&
               send_tight_length(s, (unsigned)d.length) && send_data(s, d);
    };
    [self expectTheEndAfter:^bool(FakeVNC *s) { return rows(s, H - 1, 1, ROWS); }
                    drawing:^bool(FakeVNC *s) { return rows(s, 0, H, H); }
                         as:rgb width:W height:H];
}

/// Not compressed, and shorter than the rectangle: the rows that did not come were read from
/// whatever is after the buffer.
- (void)testTightWithoutAllItsBytesIsRefused {
    enum { W = 2048, H = 600 };
    static uint32_t rgb[W * H];
    for (int i = 0; i < W * H; i++) rgb[i] = i / W < 40 ? 0x5588AA : 0;
    [self expectTheEndAfter:^bool(FakeVNC *s) {
        return begin_rect(s, 0, 0, W, H, TIGHT) && send_u8(s, 0xA0) && send_tight_length(s, 1) && send_u8(s, 0);
    } drawing:^bool(FakeVNC *s) {
        return begin_rect(s, 0, 0, W, 40, TIGHT) && send_u8(s, 0xA0) && send_tight_length(s, W * 40 * 3) &&
               send_data(s, solid(0x5588AA, W * 40, true));
    } as:rgb width:W height:H];
}

/// Nothing is wrong in these: the desktop is so large that the place of its last row, counted in
/// bits, does not fit in 32 of them, and each of Tight's filters drew before the picture.
- (void)testTightDrawsTheLastRowOfAVeryLargeDesktop {
    enum { W = 16384, H = 4097 };     // the last row starts at pixel 2^26
    static const uint32_t colours[3] = { 0x204060, 0x336699, 0xA0B0C0 };
    [self serve:^(FakeVNC *s) {
        if (!open_session(s, "RFB 003.008\n", W, H, "Large", NULL, NULL, NULL)) return;
        // Two pixels each, too few to come compressed or with a length before them.
        NSMutableData *left = [solid(colours[2], 1, true) mutableCopy];     // the gradient filter's: a
        left.length = 6;                                                    // colour, then no difference
        if (begin_rect(s, 0, H - 1, 2, 1, TIGHT) && send_u8(s, 0x00) && send_data(s, solid(colours[0], 2, true)) &&
            begin_rect(s, 2, H - 1, 2, 1, TIGHT) && send_u8(s, 0x40) && send_u8(s, 1) && send_u8(s, 1) &&
            send_data(s, solid(0, 1, true)) && send_data(s, solid(colours[1], 1, true)) && send_u8(s, 0xC0) &&
            begin_rect(s, W - 2, H - 1, 2, 1, TIGHT) && send_u8(s, 0x40) && send_u8(s, 2) && send_data(s, left))
            fakevnc_wait_for_close(s, 30);
    }];
    [self connect:nil];
    XCTAssertTrue([self waitForConnected]);
    BOOL (^lastRow)(VNCEvents *) = ^BOOL(VNCEvents *e) {
        static const int at[6] = { 0, 1, 2, 3, W - 2, W - 1 };
        if (e->imageWidth != W || e->imageHeight != H) return NO;
        const uint8_t *row = (const uint8_t *)e->image.bytes + (size_t)(H - 1) * (size_t)e->imageStride;
        for (int i = 0; i < 6; i++) {
            uint32_t px;
            memcpy(&px, row + (size_t)at[i] * 4, sizeof px);
            if ((px & 0xFFFFFF) != colours[i / 2]) return NO;
        }
        return YES;
    };
    XCTAssertTrue([self waitUntil:lastRow seconds:20], @"the last row was drawn somewhere else");
    [self closeCleanly];
}

/// GHSA-rf6f-xrv2-9p7h: the length of a run goes on for as long as its bytes are 255, and the
/// place it was read into moved on with every run.
- (void)testTRLERunThatDoesNotEndIsRefused {
    enum { SIDE = 16 };
    static const uint32_t bands[4] = { 0xFF0000, 0x00FF00, 0x0000FF, 0x808080 };
    static uint32_t rgb[SIDE * SIDE];
    for (int i = 0; i < SIDE * SIDE; i++) rgb[i] = bands[i / (SIDE * SIDE / 4)];
    [self expectTheEndAfter:^bool(FakeVNC *s) {
        NSMutableData *d = [NSMutableData data];
        for (int i = 0; i < 40; i++) {
            [d appendData:solid(0, 1, false)];
            [d increaseLengthBy:1];     // one pixel long
        }
        [d appendData:solid(0, 1, false)];
        NSMutableData *endless = [NSMutableData dataWithLength:4096];
        memset(endless.mutableBytes, 0xFF, endless.length);
        [d appendData:endless];
        return begin_rect(s, 0, 0, SIDE, SIDE, TRLE) && send_u8(s, 128) && send_data(s, d);
    } drawing:^bool(FakeVNC *s) {
        if (!begin_rect(s, 0, 0, SIDE, SIDE, TRLE) || !send_u8(s, 128)) return false;
        for (int i = 0; i < 4; i++)
            if (!send_data(s, solid(bands[i], 1, false)) || !send_u8(s, SIDE * SIDE / 4 - 1)) return false;
        return true;
    } as:rgb width:SIDE height:SIDE];
}

/// CVE-2026-32853: an UltraZip rectangle says how many smaller ones are in it (as its x) and how
/// long they are (as its y), and there can be fewer than it says.
- (void)testUltraZipWithFewerRectanglesThanItSaysIsRefused {
    enum { W = 8, H = 7 };
    static uint32_t rgb[W * H];
    for (int i = 0; i < W * H; i++) rgb[i] = (uint32_t)(i * 4) << 16 | 0x3050;
    bool (^zipped)(FakeVNC *, int) = ^bool(FakeVNC *s, int count) {
        const uint16_t box[4] = { 0, 0, htons(W), htons(H) };
        const uint32_t raw = 0;
        NSMutableData *d = [NSMutableData dataWithBytes:box length:sizeof box];
        [d appendBytes:&raw length:sizeof raw];
        [d appendBytes:rgb length:sizeof rgb];     // the engine's format is this machine's
        NSData *z = lzo_stored(d);
        return begin_rect(s, count, (int)d.length, 0, 0, ULTRAZIP) && send_u32(s, (uint32_t)z.length) &&
               send_data(s, z);
    };
    [self expectTheEndAfter:^bool(FakeVNC *s) { return zipped(s, 65535); }
                    drawing:^bool(FakeVNC *s) { return zipped(s, 1); }
                         as:rgb width:W height:H];
}

/// GHSA-jmjf-v7xp-2m4f: the length of an UltraZip rectangle's data did not fit the number it was
/// kept in, so there was no memory for it at all.
- (void)testUltraZipTooLongForItsLengthIsRefused {
    enum { W = 8, H = 8 };
    static uint32_t rgb[W * H];
    for (int i = 0; i < W * H; i++) rgb[i] = 0x123456;
    [self expectTheEndAfter:^bool(FakeVNC *s) {
        NSData *z = lzo_stored([NSMutableData dataWithLength:200]);
        return begin_rect(s, 1, 0, 64511, 0, ULTRAZIP) && send_u32(s, (uint32_t)z.length) && send_data(s, z);
    } drawing:^bool(FakeVNC *s) { return fakevnc_send_raw(s, 0, 0, W, H, rgb); }
                         as:rgb width:W height:H];
}

/// A ZRLE tile that cannot be is left out, and the session goes on: the server draws a colour,
/// sends `tile` over it, then changes the right half, and the left one must still have it.
- (void)expectNothingFromTheZRLETile:(NSData *)tile inEightBits:(BOOL)eightBit {
    enum { SIDE = 64, HALF = SIDE / 2 };
    const uint32_t first = 0xFF0000, second = 0x00FF00;
    static uint32_t rgb[SIDE * SIDE], half[HALF * SIDE];
    for (int i = 0; i < SIDE * SIDE; i++) rgb[i] = i % SIDE < HALF ? first : second;
    for (int i = 0; i < HALF * SIDE; i++) half[i] = second;
    [self serve:^(FakeVNC *s) {
        if (!open_session(s, "RFB 003.008\n", SIDE, SIDE, "Tiles", NULL, NULL, NULL)) return;
        z_stream z = { 0 };
        if (deflateInit(&z, 6) != Z_OK) return;
        NSMutableData *one = [NSMutableData dataWithBytes:"\1" length:1];     // a tile of one colour
        if (eightBit) [one appendBytes:"\7" length:1];                        // red, as BGR233
        else [one appendData:solid(first, 1, false)];
        if (send_zrle_tile(s, &z, SIDE, one) && send_zrle_tile(s, &z, SIDE, tile) &&
            fakevnc_send_raw(s, HALF, 0, HALF, SIDE, half))
            fakevnc_wait_for_close(s, 30);
        deflateEnd(&z);
    }];
    [self connect:^(VNCCoreConfig *cfg) { cfg->eightBitColor = eightBit; }];
    XCTAssertTrue([self waitForConnected]);
    XCTAssertTrue([self waitUntil:^BOOL(VNCEvents *e) { return picture_is(e, SIDE, SIDE, rgb); } seconds:10],
                  @"the wrong tile was drawn, or the session did not go on after it");
    [self closeCleanly];
}

/// A palette of 17 colours or more is not in the protocol, and its pixels, a byte each, reached
/// past the 128 colours there was room for.
- (void)testZRLEPaletteWithTooManyColoursIsLeftOut {
    NSMutableData *tile = [NSMutableData dataWithBytes:"\x11" length:1];
    [tile appendData:solid(0x0000FF, 17, false)];
    NSMutableData *pixels = [NSMutableData dataWithLength:64 * 64];
    memset(pixels.mutableBytes, 0xFF, pixels.length);
    [tile appendData:pixels];
    [self expectNothingFromTheZRLETile:tile inEightBits:NO];
}

/// A raw tile without its pixels was drawn from what an earlier one had left behind.
- (void)testZRLERawTileWithoutItsPixelsIsLeftOut {
    [self expectNothingFromTheZRLETile:[NSData dataWithBytes:"\0" length:1] inEightBits:YES];
}

@end
