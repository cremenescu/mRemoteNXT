/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#import "VNCClient.h"
#import "VNCCore.h"
#import "../LogPrivacy.h"
#import <Security/Security.h>

@interface VNCClient () {
    VNCCore *_core;
    BOOL _stopping;
    CGImageRef _pendingImage;
    BOOL _updateScheduled;
}
@property (nonatomic, copy) NSString *host;
@property (nonatomic) int port;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *password;
@property (nonatomic, copy) NSString *encodings;
@property (nonatomic) BOOL eightBitColor;
@property (nonatomic) BOOL windowsLogon;
- (void)enqueueImage:(CGImageRef)image;
- (void)answerLogon:(BOOL)allow;
@end

static void freeImageData(void *info, const void *data, size_t size) { free((void *)data); }

static CGColorSpaceRef sRGB(void) {
    static CGColorSpaceRef cs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    return cs;
}

/// The certificates a VeNCrypt X509 server is checked against: the Mac's root
/// certificates, plus those the user or an administrator has marked as trusted. Written once
/// per launch as a PEM file, which is what OpenSSL reads.
static NSString *trustAnchorsFile(void) {
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *certs = [NSMutableArray array];
        CFArrayRef anchors = NULL;
        if (SecTrustCopyAnchorCertificates(&anchors) == errSecSuccess && anchors) {
            [certs addObjectsFromArray:(__bridge NSArray *)anchors];
            CFRelease(anchors);
        }
        SecTrustSettingsDomain domains[] = { kSecTrustSettingsDomainAdmin, kSecTrustSettingsDomainUser };
        for (size_t d = 0; d < sizeof domains / sizeof domains[0]; d++) {
            CFArrayRef list = NULL;
            if (SecTrustSettingsCopyCertificates(domains[d], &list) != errSecSuccess || !list) continue;
            for (id item in (__bridge NSArray *)list) {
                SecCertificateRef cert = (__bridge SecCertificateRef)item;
                CFArrayRef settings = NULL;
                if (SecTrustSettingsCopyTrustSettings(cert, domains[d], &settings) != errSecSuccess) continue;
                // No settings at all means "always trust" as a root.
                BOOL root = !settings || CFArrayGetCount(settings) == 0;
                for (NSDictionary *entry in (__bridge NSArray *)settings) {
                    NSNumber *result = entry[(__bridge NSString *)kSecTrustSettingsResult];
                    int value = result != nil ? result.intValue : kSecTrustSettingsResultTrustRoot;
                    if (value == kSecTrustSettingsResultTrustRoot || value == kSecTrustSettingsResultTrustAsRoot) root = YES;
                }
                if (settings) CFRelease(settings);
                if (root) [certs addObject:item];
            }
            CFRelease(list);
        }
        NSMutableString *pem = [NSMutableString string];
        for (id item in certs) {
            NSData *der = CFBridgingRelease(SecCertificateCopyData((__bridge SecCertificateRef)item));
            if (!der.length) continue;
            NSString *b64 = [der base64EncodedStringWithOptions:NSDataBase64Encoding64CharacterLineLength |
                                                                NSDataBase64EncodingEndLineWithLineFeed];
            [pem appendFormat:@"-----BEGIN CERTIFICATE-----\n%@\n-----END CERTIFICATE-----\n", b64];
        }
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier ?: @"mRemoteNXT";
        NSURL *dir = [caches URLByAppendingPathComponent:bundle isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES
                                                attributes:nil error:NULL];
        NSURL *file = [dir URLByAppendingPathComponent:@"vnc-trust-anchors.pem"];
        if (pem.length && [pem writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL])
            path = file.path;
    });
    return path;
}

// MARK: - Core callbacks (connection thread)

static void core_onConnected(void *ctx, int w, int h, const char *name, bool serverIsMac) {
    VNCClient *self = (__bridge VNCClient *)ctx;
    NSString *desktop = [NSString stringWithUTF8String:name ?: ""] ?: @"";
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate vncClient:self didConnectWithWidth:w height:h desktopName:desktop
                     serverIsMac:serverIsMac];
    });
}

// Copied with the alpha byte forced on: the frame then is BGRA, premultiplied and opaque,
// the one format Core Animation shows without re-rendering it (see RDPClient.m).
static void core_onImage(void *ctx, const uint8_t *bgrx, int w, int h, int stride) {
    VNCClient *self = (__bridge VNCClient *)ctx;
    size_t len = (size_t)stride * (size_t)h;
    uint32_t *copy = malloc(len);
    if (!copy) return;
    const uint32_t *src = (const uint32_t *)bgrx;
    size_t words = len / 4;
    for (size_t i = 0; i < words; i++) copy[i] = src[i] | 0xFF000000u;
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, copy, len, freeImageData);
    CGBitmapInfo info = kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;
    CGImageRef img = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)stride, sRGB(), info,
                                   provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    if (!img) return;
    [self enqueueImage:img];
    CGImageRelease(img);
}

static void core_onCursorShape(void *ctx, const uint8_t *bgra, int w, int h, int hotX, int hotY) {
    VNCClient *self = (__bridge VNCClient *)ctx;
    size_t len = (size_t)w * (size_t)h * 4;
    void *copy = malloc(len);
    if (!copy) return;
    memcpy(copy, bgra, len);
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, copy, len, freeImageData);
    CGBitmapInfo info = kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;
    CGImageRef img = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)w * 4, sRGB(), info,
                                   provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    if (!img) return;
    CGPoint hot = CGPointMake(hotX, hotY);
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self.delegate respondsToSelector:@selector(vncClient:didUpdateCursor:hotSpot:)])
            [self.delegate vncClient:self didUpdateCursor:img hotSpot:hot];
        CGImageRelease(img);
    });
}

static void core_onClipboardText(void *ctx, const char *utf8) {
    VNCClient *self = (__bridge VNCClient *)ctx;
    NSString *text = [NSString stringWithUTF8String:utf8];
    if (!text) return;
    // Windows servers send CRLF; the Mac's text uses LF. (A NUL the extended clipboard
    // counts in the text has already ended the C string.)
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    if (!text.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self.delegate respondsToSelector:@selector(vncClient:didReceiveClipboardText:)])
            [self.delegate vncClient:self didReceiveClipboardText:text];
    });
}

// The connection's thread waits for the answer; closing the connection sets it free as well.
static void core_onLogon(void *ctx, bool verified, bool passwordSent) {
    VNCClient *self = (__bridge VNCClient *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^reply)(BOOL) = ^(BOOL allow) { [self answerLogon:allow]; };
        if ([self.delegate respondsToSelector:@selector(vncClient:willLogOnVerified:passwordSent:reply:)])
            [self.delegate vncClient:self willLogOnVerified:verified passwordSent:passwordSent reply:reply];
        else
            reply(verified || !passwordSent);
    });
}

static void core_onDisconnected(void *ctx, const char *err, const char *reasonKey) {
    NSString *message = err ? [NSString stringWithUTF8String:err] : nil;
    NSString *reason = reasonKey ? [NSString stringWithUTF8String:reasonKey] : nil;
    // The +1 the core held since -start comes back to ARC here: the thread is done.
    VNCClient *self = (__bridge_transfer VNCClient *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate vncClient:self didDisconnectWithError:message reason:reason];
    });
}

@implementation VNCClient

+ (void)setDiagnosticLogging:(BOOL)enabled directory:(NSString *)directory {
    vnccore_set_diagnostic_logging(enabled, directory.fileSystemRepresentation);
}

+ (void)setLogHidesServers:(BOOL)servers {
    // The only file this log can name is the trust anchors', which is in the home folder: that
    // one stays out without a switch.
    logprivacy_set_hidden(LOGPRIVACY_VNC, servers, true);
}

- (instancetype)initWithHost:(NSString *)host port:(int)port username:(NSString *)username
                    password:(NSString *)password encodings:(NSString *)encodings
               eightBitColor:(BOOL)eightBitColor windowsLogon:(BOOL)windowsLogon {
    if (self = [super init]) {
        _host = [host copy];
        _port = port;
        _username = [username copy];
        _password = [password copy];
        _encodings = [encodings copy];
        _eightBitColor = eightBitColor;
        _windowsLogon = windowsLogon;
    }
    return self;
}

- (void)start {
    if (_core) return;
    VNCCoreCallbacks cb = {
        .onConnected = core_onConnected,
        .onImage = core_onImage,
        .onCursorShape = core_onCursorShape,
        .onClipboardText = core_onClipboardText,
        .onDisconnected = core_onDisconnected,
        .onLogon = core_onLogon,
    };
    NSString *anchors = trustAnchorsFile();
    VNCCoreConfig config = {
        .host = self.host.UTF8String,
        .port = self.port,
        .username = self.username.UTF8String,
        .password = self.password.UTF8String,
        .encodings = self.encodings.UTF8String,
        .eightBitColor = self.eightBitColor,
        .auth = self.windowsLogon ? VNCCORE_AUTH_WINDOWS : VNCCORE_AUTH_VNC,
        .trustAnchorsFile = anchors.fileSystemRepresentation,
    };
    // The core holds a +1 on self for as long as the connection lives (handed back in
    // core_onDisconnected).
    void *ctx = (__bridge_retained void *)self;
    _core = vnccore_create(&config, cb, ctx);
    if (!_core) {
        VNCClient *me = (__bridge_transfer VNCClient *)ctx;
        dispatch_async(dispatch_get_main_queue(), ^{
            [me.delegate vncClient:me didDisconnectWithError:nil reason:@"VNC.Reason.HandshakeFailed"];
        });
        return;
    }
    vnccore_start(_core);
}

- (void)stop {
    _stopping = YES;
    if (_core) vnccore_stop(_core);
}

- (void)answerLogon:(BOOL)allow {
    if (_core) vnccore_answer_logon(_core, allow);
}

- (void)pointerAtX:(int)x y:(int)y buttons:(int)mask {
    if (_core && !_stopping) vnccore_pointer(_core, x, y, mask);
}

- (void)key:(uint32_t)keysym down:(BOOL)down {
    if (_core && !_stopping) vnccore_key(_core, keysym, down);
}

- (void)sendClipboardText:(NSString *)text {
    if (_core && !_stopping && text.length) vnccore_clipboard(_core, text.UTF8String);
}

- (void)dealloc {
    // Reached only once the thread is done: until then the core holds a reference.
    if (_core) vnccore_free(_core);
    if (_pendingImage) CGImageRelease(_pendingImage);
}

// Only the latest frame matters: one waiting for the main thread is replaced by a newer one.
- (void)enqueueImage:(CGImageRef)img {
    @synchronized (self) {
        if (_pendingImage) CGImageRelease(_pendingImage);
        _pendingImage = CGImageRetain(img);
        if (_updateScheduled) return;
        _updateScheduled = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        CGImageRef image;
        @synchronized (self) {
            image = self->_pendingImage;
            self->_pendingImage = NULL;
            self->_updateScheduled = NO;
        }
        if (!image) return;
        [self.delegate vncClient:self didUpdateImage:image];
        CGImageRelease(image);
    });
}

@end
