/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// The RDP engine (App/RDP/RDPCore.c) without a server: what it sends for the mouse and the
// keyboard, the settings it gives FreeRDP, the clipboard and display channels driven by hand,
// and the table of reasons a session ends. Nothing here connects anywhere; RDPSessionTests
// does, against a server inside the test process.

#import <XCTest/XCTest.h>
#include <sys/stat.h>

#include "RDPProbe.h"

// The wire values, as MS-RDPBCGR and MS-RDPECLIP name them.
enum {
    kPointerWheel = 0x0200, kPointerMove = 0x0800, kPointerDown = 0x8000,
    kPointerLeft = 0x1000, kPointerRight = 0x2000, kPointerMiddle = 0x4000,
    kKeyExtended = 0x0100, kKeyRelease = 0x8000,
};
enum { kTextFormat = 13, kDIBFormat = 8, kDIBV5Format = 17 };
enum {
    kLongFormatNames = 0x02, kStreamFiles = 0x04, kNoFilePaths = 0x08, kCanLock = 0x10, kHugeFiles = 0x20,
};

// MARK: - What the engine calls back with

@interface RDPEvents : NSObject {
@public
    NSMutableArray<NSString *> *lines;
    NSData *data;                               // of the last data or contents callback
    NSMutableArray<NSString *> *files;          // of the last file list: "name size|dir"
}
@end

@implementation RDPEvents
- (instancetype)init {
    if ((self = [super init])) {
        lines = [NSMutableArray array];
        files = [NSMutableArray array];
    }
    return self;
}
@end

static void note(void *ctx, NSString *line) { [((__bridge RDPEvents *)ctx)->lines addObject:line]; }

static void on_formats(void *ctx, bool text, bool image) {
    note(ctx, [NSString stringWithFormat:@"formats text=%d image=%d", text, image]);
}

static void on_data(void *ctx, uint32_t format, const uint8_t *bytes, uint32_t size) {
    ((__bridge RDPEvents *)ctx)->data = [NSData dataWithBytes:bytes length:size];
    note(ctx, [NSString stringWithFormat:@"data %u %u", format, size]);
}

static void on_wants(void *ctx, uint32_t format) { note(ctx, [NSString stringWithFormat:@"wants %u", format]); }

static void on_wants_files(void *ctx) { note(ctx, @"wants files"); }

static void on_files(void *ctx, const RDPCoreRemoteFile *list, uint32_t count, uint32_t clipDataId) {
    RDPEvents *e = (__bridge RDPEvents *)ctx;
    [e->files removeAllObjects];
    for (uint32_t i = 0; i < count; i++) {
        NSUInteger length = 0;
        while (length < 260 && list[i].name[length]) length++;
        NSString *name = [NSString stringWithCharacters:list[i].name length:length];
        [e->files addObject:list[i].isDirectory ? [name stringByAppendingString:@" dir"]
                                                : [NSString stringWithFormat:@"%@ %llu", name, list[i].size]];
    }
    note(ctx, [NSString stringWithFormat:@"files %u clip %u", count, clipDataId]);
}

static void on_contents(void *ctx, uint32_t streamId, bool ok, const uint8_t *bytes, uint32_t size) {
    ((__bridge RDPEvents *)ctx)->data = bytes ? [NSData dataWithBytes:bytes length:size] : nil;
    note(ctx, [NSString stringWithFormat:@"contents %u %s %u", streamId, ok ? "ok" : "fail", size]);
}

static void on_closed(void *ctx) { note(ctx, @"closed"); }

static RDPCoreCallbacks recording_callbacks(void) {
    RDPCoreCallbacks cb = {0};
    cb.onClipboardRemoteFormats = on_formats;
    cb.onClipboardRemoteData = on_data;
    cb.onClipboardDataRequested = on_wants;
    cb.onClipboardFilesRequested = on_wants_files;
    cb.onClipboardRemoteFiles = on_files;
    cb.onClipboardFileContents = on_contents;
    cb.onClipboardChannelClosed = on_closed;
    return cb;
}

typedef struct {
    const char *host;
    int port;
    const char *user, *domain, *password;
    int width, height, scale;
    const char *share;
    int legacyGraphics;
} CoreArgs;

static CoreArgs defaults(void) {
    return (CoreArgs){ .host = "rdp.example.test", .user = "", .domain = "", .password = "" };
}

static NSArray<NSString *> *lines_of(char *text) {
    NSString *s = text ? @(text) : @"";
    free(text);
    return s.length ? [s componentsSeparatedByString:@"\n"] : @[];
}

/// The low nine bits of a wheel event, as the signed rotation they carry.
static int rotation_of(uint16_t flags) {
    int r = flags & 0x01FF;
    return (r & 0x0100) ? r - 0x0200 : r;
}

@interface RDPEngineTests : XCTestCase
@end

@implementation RDPEngineTests {
    RDPEvents *_events;
    RDPCore *_core;
    RDPProbeClipboard *_clip;
    RDPProbeDisplay *_display;
    NSURL *_scratch;
}

- (void)setUp {
    _events = [RDPEvents new];
    rdpprobe_record_input(true);
}

- (void)tearDown {
    rdpprobe_record_input(false);
    if (_clip) rdpprobe_clipboard_detach(_clip);
    if (_display) rdpprobe_display_detach(_display);
    if (_core) rdpcore_free(_core);
    if (_scratch) [NSFileManager.defaultManager removeItemAtURL:_scratch error:NULL];
}

- (RDPCore *)make:(CoreArgs)a {
    return [self make:a callbacks:recording_callbacks()];
}

- (RDPCore *)make:(CoreArgs)a callbacks:(RDPCoreCallbacks)cb {
    if (_clip) { rdpprobe_clipboard_detach(_clip); _clip = NULL; }
    if (_core) rdpcore_free(_core);
    _core = rdpcore_create(a.host, a.port, a.user, a.domain, a.password, a.width, a.height, a.scale,
                           a.share, a.legacyGraphics, cb, (__bridge void *)_events);
    XCTAssertTrue(_core != NULL);
    return _core;
}

- (RDPCore *)core { return _core ? _core : [self make:defaults()]; }

/// A folder of the test's own, removed afterwards.
- (NSURL *)folder:(NSString *)name {
    if (!_scratch) {
        _scratch = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
            URLByAppendingPathComponent:[@"EngineTests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    }
    NSURL *url = [_scratch URLByAppendingPathComponent:name];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtURL:url withIntermediateDirectories:YES
                                                          attributes:nil error:NULL]);
    return url;
}

- (NSArray<NSString *> *)sentInput {
    RDPProbeInput in[512];
    const int n = rdpprobe_take_input(in, 512);
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (int i = 0; i < n; i++) {
        switch (in[i].kind) {
            case RDPPROBE_MOUSE:
                [out addObject:[NSString stringWithFormat:@"mouse 0x%04X %u,%u", in[i].flags, in[i].x, in[i].y]];
                break;
            case RDPPROBE_KEY:
                // Down and up as the wire tells them (the release bit), plus the extended prefix.
                [out addObject:[NSString stringWithFormat:@"key %@ 0x%02X%@", (in[i].flags & kKeyRelease) ? @"up" : @"down",
                                                          in[i].code, (in[i].flags & kKeyExtended) ? @" ext" : @""]];
                break;
            case RDPPROBE_PAUSE:
                [out addObject:@"pause"];
                break;
            case RDPPROBE_UNICODE:
                [out addObject:[NSString stringWithFormat:@"unicode %@ U+%04X", (in[i].flags & kKeyRelease) ? @"up" : @"down",
                                                          in[i].code]];
                break;
        }
    }
    return out;
}

- (NSArray<NSString *> *)clipboardSent { return lines_of(rdpprobe_clipboard_take_sent(_clip)); }

- (NSArray<NSString *> *)events {
    NSArray<NSString *> *lines = [_events->lines copy];
    [_events->lines removeAllObjects];
    return lines;
}

// MARK: - Mouse wheel (issue #18)

- (void)testWheelGoesOutInStepsOfAtMostTwoNotches {
    RDPCore *core = self.core;
    rdpcore_scroll(core, -3, 10, 20);
    XCTAssertEqualObjects(self.sentInput, (@[ @"mouse 0x0310 10,20", @"mouse 0x0388 10,20" ]));
    rdpcore_scroll(core, 3, 10, 20);
    XCTAssertEqualObjects(self.sentInput, (@[ @"mouse 0x02F0 10,20", @"mouse 0x0278 10,20" ]));
    rdpcore_scroll(core, 1, 0, 0);
    XCTAssertEqualObjects(self.sentInput, @[ @"mouse 0x0278 0,0" ]);
    rdpcore_scroll(core, -1, 0, 0);
    XCTAssertEqualObjects(self.sentInput, @[ @"mouse 0x0388 0,0" ]);
    rdpcore_scroll(core, 0, 0, 0);
    XCTAssertEqualObjects(self.sentInput, @[]);
}

- (void)testWheelEventsAddUpToTheNotchesTurned {
    RDPCore *core = self.core;
    for (int steps = -25; steps <= 25; steps++) {
        rdpcore_scroll(core, steps, 1, 1);
        RDPProbeInput in[64];
        const int n = rdpprobe_take_input(in, 64);
        int total = 0;
        for (int i = 0; i < n; i++) {
            XCTAssertEqual(in[i].flags & ~0x01FF, kPointerWheel, @"%d notches: only the wheel flag and the rotation", steps);
            const int r = rotation_of(in[i].flags);
            XCTAssertTrue(r != 0 && r >= -240 && r <= 240, @"%d notches: %d in one event", steps, r);
            total += r;
        }
        XCTAssertEqual(total, steps * 120, @"%d notches", steps);
        XCTAssertEqual(n, (abs(steps) + 1) / 2, @"%d notches", steps);
    }
}

// MARK: - Mouse buttons and keys

- (void)testButtonsAndMoves {
    RDPCore *core = self.core;
    rdpcore_mouse_move(core, 5, 6);
    rdpcore_mouse_button(core, 1, true, 5, 6);
    rdpcore_mouse_button(core, 1, false, 5, 6);
    rdpcore_mouse_button(core, 2, true, 7, 8);
    rdpcore_mouse_button(core, 2, false, 7, 8);
    rdpcore_mouse_button(core, 3, true, 9, 10);
    rdpcore_mouse_button(core, 3, false, 9, 10);
    rdpcore_mouse_button(core, 4, true, 9, 10);   // no fourth button in TS_POINTER_EVENT
    XCTAssertEqualObjects(self.sentInput, (@[
        @"mouse 0x0800 5,6",
        @"mouse 0x9000 5,6", @"mouse 0x1000 5,6",
        @"mouse 0xA000 7,8", @"mouse 0x2000 7,8",
        @"mouse 0xC000 9,10", @"mouse 0x4000 9,10",
    ]));
    (void)kPointerMove; (void)kPointerDown; (void)kPointerLeft; (void)kPointerRight; (void)kPointerMiddle;
}

- (void)testSpecialKeysSendTheirScancodes {
    RDPCore *core = self.core;
    const struct { int key; const char *code; } table[] = {
        { RDPCORE_KEY_ENTER, "0x1C" }, { RDPCORE_KEY_BACKSPACE, "0x0E" }, { RDPCORE_KEY_TAB, "0x0F" },
        { RDPCORE_KEY_ESCAPE, "0x01" }, { RDPCORE_KEY_SPACE, "0x39" }, { RDPCORE_KEY_UP, "0x48 ext" },
        { RDPCORE_KEY_DOWN, "0x50 ext" }, { RDPCORE_KEY_LEFT, "0x4B ext" }, { RDPCORE_KEY_RIGHT, "0x4D ext" },
        { RDPCORE_KEY_DELETE, "0x53 ext" }, { RDPCORE_KEY_SHIFT, "0x2A" }, { RDPCORE_KEY_CONTROL, "0x1D" },
        { RDPCORE_KEY_ALT, "0x38" }, { RDPCORE_KEY_COMMAND, "0x5B ext" },
    };
    for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
        rdpcore_key_special(core, table[i].key, true);
        rdpcore_key_special(core, table[i].key, false);
        XCTAssertEqualObjects(self.sentInput, (@[ [NSString stringWithFormat:@"key down %s", table[i].code],
                                                  [NSString stringWithFormat:@"key up %s", table[i].code] ]));
    }
    rdpcore_key_special(core, 99, true);
    XCTAssertEqualObjects(self.sentInput, @[]);
}

/// The keys that type no character go by WinPR's table for Apple keycodes, which comes with
/// FreeRDP from Homebrew: a FreeRDP update that moved one of them fails here.
- (void)testMacKeysWithoutACharacterGetTheirScancodesFromWinPR {
    const struct { uint16_t keyCode; uint16_t scancode; const char *name; } table[] = {
        { 122, 0x3B, "F1" }, { 120, 0x3C, "F2" }, { 99, 0x3D, "F3" }, { 118, 0x3E, "F4" },
        { 96, 0x3F, "F5" }, { 97, 0x40, "F6" }, { 98, 0x41, "F7" }, { 100, 0x42, "F8" },
        { 101, 0x43, "F9" }, { 109, 0x44, "F10" }, { 103, 0x57, "F11" }, { 111, 0x58, "F12" },
        { 105, 0x137, "F13 (Print Screen)" }, { 107, 0x65, "F14" }, { 113, 0x146, "F15 (Break)" },
        { 106, 0x67, "F16" }, { 64, 0x68, "F17" }, { 79, 0x69, "F18" }, { 80, 0x6A, "F19" },
        { 90, 0x6B, "F20" },
        { 115, 0x147, "Home" }, { 119, 0x14F, "End" }, { 116, 0x149, "Page Up" },
        { 121, 0x151, "Page Down" }, { 114, 0x152, "Help (Insert)" },
    };
    for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
        XCTAssertEqual(rdpcore_scancode_for_mac_keycode(table[i].keyCode), table[i].scancode, @"%s", table[i].name);
    }
}

/// Pause has no scancode of its own; FreeRDP's pause event sends E1 1D 45, press and release
/// together, as mstsc does.
- (void)testPauseGoesAsFreeRDPsPauseEvent {
    rdpcore_key_pause(self.core);
    XCTAssertEqualObjects(self.sentInput, @[ @"pause" ]);
}

- (void)testScancodesAndTypedText {
    RDPCore *core = self.core;
    rdpcore_key_scancode(core, 0x2E, false, true);     // C
    rdpcore_key_scancode(core, 0x2E, false, false);
    rdpcore_key_scancode(core, 0x1D, true, true);      // right Control
    rdpcore_key_scancode(core, 0x1D, true, false);
    rdpcore_key_unicode(core, 0x0219, true);           // ș
    rdpcore_key_unicode(core, 0x0219, false);
    XCTAssertEqualObjects(self.sentInput, (@[
        @"key down 0x2E", @"key up 0x2E", @"key down 0x1D ext", @"key up 0x1D ext",
        @"unicode down U+0219", @"unicode up U+0219",
    ]));
}

// MARK: - Files

/// FreeRDP sets the umask of the whole process with every session, and leaves it there.
- (void)testASessionDoesNotMakeTheAppsFilesPrivate {
    const mode_t own = umask(022);
    [self make:defaults()];
    XCTAssertEqual(umask(own), 022);
}

/// What FreeRDP writes by itself, such as the licences servers give it, goes there.
- (void)testFreeRDPsOwnFolderIsPrivate {
    NSURL *config = [self folder:@"config"];
    const char *old = getenv("XDG_CONFIG_HOME");
    NSString *before = old ? @(old) : nil;
    setenv("XDG_CONFIG_HOME", config.fileSystemRepresentation, 1);
    const mode_t own = umask(022);
    RDPCore *core = [self make:defaults()];
    umask(own);
    if (before) setenv("XDG_CONFIG_HOME", before.fileSystemRepresentation, 1);
    else unsetenv("XDG_CONFIG_HOME");
    const char *path = rdpprobe_string(core, "FreeRDP_ConfigPath");
    XCTAssertTrue(path && [@(path) hasPrefix:config.path], @"%s", path);
    struct stat folder = { 0 };
    XCTAssertEqual(stat(path, &folder), 0);
    XCTAssertEqual(folder.st_mode & 0777, 0700);
}

// MARK: - Settings

- (void)testAnEmptyConnectionGetsTheDefaults {
    RDPCore *core = self.core;
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_ServerPort"), 3389u);
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_DesktopWidth"), 1280u);
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_DesktopHeight"), 800u);
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_ColorDepth"), 32u);
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_ServerHostname")), @"rdp.example.test");
    // Empty account fields are left unset, not set to "".
    XCTAssertTrue(rdpprobe_string(core, "FreeRDP_Username") == NULL);
    XCTAssertTrue(rdpprobe_string(core, "FreeRDP_Domain") == NULL);
    XCTAssertTrue(rdpprobe_string(core, "FreeRDP_Password") == NULL);
    XCTAssertFalse(rdpprobe_bool(core, "FreeRDP_DeviceRedirection"));
    XCTAssertEqual(rdpprobe_drive_count(core), 0);
}

- (void)testTheSessionIsSetUpAsTheAppNeedsIt {
    RDPCore *core = self.core;
    // Each codec decodes on the session's own thread (the multi-session crash at startup).
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_ThreadingFlags"), 1u);
    // The app checks certificates itself (RDPCertificateTrust); FreeRDP must not accept them all.
    XCTAssertFalse(rdpprobe_bool(core, "FreeRDP_IgnoreCertificate"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_ExternalCertificateManagement"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_RedirectClipboard"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_SoftwareGdi"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_SupportDisplayControl"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_DynamicResolutionUpdate"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_AutoReconnectionEnabled"));
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_AutoReconnectMaxRetries"), 10u);
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_TcpKeepAliveDelay"), 60u);
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_TcpKeepAliveInterval"), 15u);
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_TcpKeepAliveRetries"), 4u);
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_SupportGraphicsPipeline"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_GfxH264"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_GfxProgressive"));
}

- (void)testTheAccountAndAddressGoToFreeRDP {
    CoreArgs a = defaults();
    a.host = "10.0.0.5";
    a.port = 3390;
    a.user = "admin";
    a.domain = "LAB";
    a.password = "lab-password";
    a.width = 1024;
    a.height = 768;
    RDPCore *core = [self make:a];
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_ServerHostname")), @"10.0.0.5");
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_ServerPort"), 3390u);
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_Username")), @"admin");
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_Domain")), @"LAB");
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_Password")), @"lab-password");
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_DesktopWidth"), 1024u);
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_DesktopHeight"), 768u);
}

- (void)testScaleIsOneOfTheThreeValuesTheProtocolAllows {
    // MS-RDPBCGR allows only 100, 140 and 180 as the device scale; the engine also puts it in
    // the desktop scale slot, which FreeRDP 3.27.1 swaps with it.
    const int cases[][2] = {
        { 0, 100 }, { 99, 100 }, { 100, 100 }, { 139, 100 }, { 140, 140 }, { 179, 140 },
        { 180, 180 }, { 200, 180 }, { 500, 180 }, { 501, 100 },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        CoreArgs a = defaults();
        a.scale = cases[i][0];
        RDPCore *core = [self make:a];
        XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_DesktopScaleFactor"), (uint32_t)cases[i][1], @"%d%%", cases[i][0]);
        XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_DeviceScaleFactor"), (uint32_t)cases[i][1], @"%d%%", cases[i][0]);
    }
}

- (void)testLegacyGraphicsTurnsThePipelineOff {
    CoreArgs a = defaults();
    a.legacyGraphics = 1;
    XCTAssertFalse(rdpprobe_bool([self make:a], "FreeRDP_SupportGraphicsPipeline"));
}

- (void)testTheServerIsOfferedTheTwoOldestGraphicsVersions {
    // Read off the channel: the filter counts positions in a list the library builds, so the
    // setting alone would not show an update that moves them.
    uint32_t versions[32] = {0};
    XCTAssertEqual(rdpprobe_graphics_versions(self.core, versions, 32), 2);
    XCTAssertEqual(versions[0], 0x00080004u);   // 8
    XCTAssertEqual(versions[1], 0x00080105u);   // 8.1
}

- (void)testTheNewerGraphicsVersionsAreOfferedWhenAskedFor {
    // Older libraries have nothing newer than 8.1 to offer with the settings the app uses.
    XCTSkipUnless(rdpprobe_library_is_at_least(3, 34), @"this FreeRDP offers versions 8 and 8.1 only");
    rdpcore_set_newer_graphics(self.core, true);
    uint32_t versions[32] = {0};
    XCTAssertGreaterThan(rdpprobe_graphics_versions(self.core, versions, 32), 2);
    XCTAssertEqual(versions[0], 0x00080004u);
    XCTAssertEqual(versions[1], 0x00080105u);
    BOOL newest = NO;
    for (size_t i = 0; i < 32; i++) newest |= versions[i] == 0x000A0701u;   // 10.7
    XCTAssertTrue(newest);
}

- (void)testAFolderIsSharedUnderASafeName {
    const struct { NSString *folder; NSString *share; } cases[] = {
        { @"Proiecte", @"Proiecte" },
        { @"My Share (2)", @"My_Share_2" },
        { @"backup-2026_v1", @"backup-2026_v1" },
        { @"  two  spaces", @"two_spaces" },
        { @"(#)", @"mRemoteNXT" },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        NSURL *folder = [self folder:cases[i].folder];
        CoreArgs a = defaults();
        a.share = folder.path.fileSystemRepresentation;
        RDPCore *core = [self make:a];
        XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_DeviceRedirection"));
        XCTAssertEqual(rdpprobe_drive_count(core), 1, @"%@", cases[i].folder);
        char name[128], path[1024];
        XCTAssertTrue(rdpprobe_drive(core, 0, name, sizeof(name), path, sizeof(path)));
        XCTAssertEqualObjects(@(name), cases[i].share, @"%@", cases[i].folder);
        XCTAssertEqualObjects(@(path), folder.path);
    }
}

- (void)testSoundPlaysWhereTheConnectionSays {
    RDPCore *core = self.core;
    char args[256];
    rdpcore_set_sound(core, RDPCORE_SOUND_LOCAL);
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_AudioPlayback"));
    XCTAssertFalse(rdpprobe_bool(core, "FreeRDP_RemoteConsoleAudio"));
    // Both channels, since the server picks one, each on the AudioQueue backend.
    XCTAssertTrue(rdpprobe_static_channel(core, "rdpsnd", args, sizeof(args)));
    XCTAssertEqualObjects(@(args), @"rdpsnd sys:mrng");
    XCTAssertTrue(rdpprobe_dynamic_channel(core, "rdpsnd", args, sizeof(args)));
    XCTAssertEqualObjects(@(args), @"rdpsnd sys:mrng");

    RDPCore *remote = [self make:defaults()];
    rdpcore_set_sound(remote, RDPCORE_SOUND_REMOTE);
    XCTAssertFalse(rdpprobe_bool(remote, "FreeRDP_AudioPlayback"));
    XCTAssertTrue(rdpprobe_bool(remote, "FreeRDP_RemoteConsoleAudio"));
    XCTAssertFalse(rdpprobe_static_channel(remote, "rdpsnd", args, sizeof(args)));

    RDPCore *none = [self make:defaults()];
    rdpcore_set_sound(none, RDPCORE_SOUND_NONE);
    XCTAssertFalse(rdpprobe_bool(none, "FreeRDP_AudioPlayback"));
    XCTAssertFalse(rdpprobe_bool(none, "FreeRDP_RemoteConsoleAudio"));
    XCTAssertFalse(rdpprobe_dynamic_channel(none, "rdpsnd", args, sizeof(args)));
}

- (void)testGatewayAlwaysOrWhenNeeded {
    RDPCore *core = self.core;
    rdpcore_set_gateway(core, "gw.example.test", 0, 2, true, "gwuser", "GWDOM", "gw-password");
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_GatewayEnabled"));
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_GatewayUsageMethod"), 2u);   // TSC_PROXY_MODE_DETECT
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_GatewayBypassLocal"));
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_GatewayHostname")), @"gw.example.test");
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_GatewayPort"), 443u);
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_GatewayHttpTransport"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_GatewayRpcTransport"));
    XCTAssertTrue(rdpprobe_bool(core, "FreeRDP_GatewayUseSameCredentials"));
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_GatewayUsername")), @"gwuser");
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_GatewayDomain")), @"GWDOM");
    XCTAssertEqualObjects(@(rdpprobe_string(core, "FreeRDP_GatewayPassword")), @"gw-password");

    RDPCore *always = [self make:defaults()];
    rdpcore_set_gateway(always, "gw.example.test", 8443, 1, false, "", "", "");
    XCTAssertTrue(rdpprobe_bool(always, "FreeRDP_GatewayEnabled"));
    XCTAssertEqual(rdpprobe_uint32(always, "FreeRDP_GatewayUsageMethod"), 1u); // TSC_PROXY_MODE_DIRECT
    XCTAssertFalse(rdpprobe_bool(always, "FreeRDP_GatewayBypassLocal"));
    XCTAssertEqual(rdpprobe_uint32(always, "FreeRDP_GatewayPort"), 8443u);
    XCTAssertFalse(rdpprobe_bool(always, "FreeRDP_GatewayUseSameCredentials"));
    XCTAssertTrue(rdpprobe_string(always, "FreeRDP_GatewayUsername") == NULL);

    RDPCore *none = [self make:defaults()];
    rdpcore_set_gateway(none, "", 443, 1, false, "x", "", "y");
    XCTAssertFalse(rdpprobe_bool(none, "FreeRDP_GatewayEnabled"));
}

- (void)testKeyboardLayoutSetAfterCreatingStillGoesOut {
    RDPCore *core = self.core;
    rdpcore_set_keyboard_layout(core, 0x00000418);      // Romanian (Legacy)
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_KeyboardLayout"), 0x418u);
    rdpcore_set_keyboard_layout(core, 0);               // 0 says nothing: the layout set stays
    XCTAssertEqual(rdpprobe_uint32(core, "FreeRDP_KeyboardLayout"), 0x418u);
}

/// FreeRDP's own prompt for a missing account (client_cli_authenticate_ex) reads the terminal,
/// which a GUI app does not have: with no password saved the connection ended as
/// ERRCONNECT_CONNECT_CANCELLED, a code with no sentence, and an app started from a terminal
/// waited for a password typed there.
- (void)testMissingPasswordIsNotAskedForOnATerminal {
    XCTAssertFalse(rdpprobe_asks_on_terminal(self.core));
}

/// Network Level Authentication, RDSTLS and an RD Gateway sign in before the session starts:
/// without a password the connection stops there and says what to add.
- (void)testAConnectionWithoutAPasswordStopsAndSaysSo {
    for (NSString *reason in @[ @"nla", @"rdstls", @"gateway" ]) {
        const char *key = NULL;
        XCTAssertFalse(rdpprobe_authenticate(self.core, reason.UTF8String, "tester", NULL, &key), @"%@", reason);
        XCTAssertEqualObjects(key ? @(key) : nil, @"RDP.Reason.NoPassword", @"%@", reason);
        key = NULL;
        XCTAssertFalse(rdpprobe_authenticate(self.core, reason.UTF8String, "tester", "", &key), @"%@", reason);
        XCTAssertEqualObjects(key ? @(key) : nil, @"RDP.Reason.NoPassword", @"%@", reason);
    }
}

/// The same for a missing user name; with neither, the password is what the sentence names.
- (void)testAConnectionWithoutAUserNameStopsAndSaysSo {
    const char *key = NULL;
    XCTAssertFalse(rdpprobe_authenticate(self.core, "nla", NULL, "letmein", &key));
    XCTAssertEqualObjects(key ? @(key) : nil, @"RDP.Reason.NoUser");
    key = NULL;
    XCTAssertFalse(rdpprobe_authenticate(self.core, "gateway", "", "letmein", &key));
    XCTAssertEqualObjects(key ? @(key) : nil, @"RDP.Reason.NoUser");
    key = NULL;
    XCTAssertFalse(rdpprobe_authenticate(self.core, "nla", NULL, NULL, &key));
    XCTAssertEqualObjects(key ? @(key) : nil, @"RDP.Reason.NoPassword");
}

/// With TLS or Standard RDP Security FreeRDP asks every time, and nothing is missing: an
/// account it lacks is typed on Windows' own sign-in screen.
- (void)testWithoutNLAWindowsSignsInOnItsOwnScreen {
    for (NSString *reason in @[ @"tls", @"rdp" ]) {
        const char *key = "unset";
        XCTAssertTrue(rdpprobe_authenticate(self.core, reason.UTF8String, NULL, NULL, &key), @"%@", reason);
        XCTAssertTrue(key == NULL, @"%@: %s", reason, key);
        XCTAssertTrue(rdpprobe_authenticate(self.core, reason.UTF8String, "tester", "letmein", &key), @"%@", reason);
    }
}

- (void)testASavedAccountGoesThrough {
    for (NSString *reason in @[ @"nla", @"rdstls", @"gateway" ]) {
        const char *key = "unset";
        XCTAssertTrue(rdpprobe_authenticate(self.core, reason.UTF8String, "tester", "letmein", &key), @"%@", reason);
        XCTAssertTrue(key == NULL, @"%@: %s", reason, key);
    }
}

/// A smart card PIN has nowhere to be typed: the connection stops, on FreeRDP's own wording.
- (void)testASmartCardPINIsNotAskedFor {
    XCTAssertFalse(rdpprobe_authenticate(self.core, "smartcard", "tester", NULL, NULL));
}

// MARK: - Display control

- (void)testDesktopSizeAskedForBeforeTheDisplayChannelIsSentWhenItOpens {
    CoreArgs a = defaults();
    a.width = 1280;
    a.height = 800;
    a.scale = 200;
    RDPCore *core = [self make:a];
    // A restored tab lays out full size before the channel exists.
    rdpcore_resize(core, 1601, 1001, 200);
    _display = rdpprobe_display_attach(core);
    XCTAssertEqualObjects(lines_of(rdpprobe_display_take_sent(_display)), @[ @"1600x1000 scale 180/180 primary" ]);
    rdpcore_resize(core, 1024, 768, 140);
    XCTAssertEqualObjects(lines_of(rdpprobe_display_take_sent(_display)), @[ @"1024x768 scale 140/140 primary" ]);
    rdpcore_resize(core, 800, 600, 600);                // out of range: 100%
    XCTAssertEqualObjects(lines_of(rdpprobe_display_take_sent(_display)), @[ @"800x600 scale 100/100 primary" ]);
    rdpprobe_display_detach(_display);
    _display = NULL;
    rdpcore_resize(core, 640, 480, 100);                // nothing to send it on, and no crash
}

// MARK: - Clipboard

- (void)attachClipboardWithServerFlags:(uint32_t)flags {
    _clip = rdpprobe_clipboard_attach(self.core);
    rdpprobe_clipboard_server_caps(_clip, flags);
    rdpprobe_clipboard_monitor_ready(_clip);
}

- (void)testNothingIsOfferedBeforeTheServerIsReady {
    _clip = rdpprobe_clipboard_attach(self.core);
    XCTAssertFalse(rdpcore_clipboard_announce(_core, true, false, false));
    XCTAssertFalse(rdpcore_clipboard_request_file_contents(_core, 1, 0, true, 0, 0, 0));
    rdpcore_clipboard_unlock(_core, 3);
    XCTAssertEqualObjects(self.clipboardSent, @[]);
}

- (void)testMonitorReadyIsAnsweredWithCapabilitiesThenAnEmptyList {
    [self attachClipboardWithServerFlags:kLongFormatNames];
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"caps v2 flags 0x00000002", @"formats" ]));
    XCTAssertTrue(rdpcore_clipboard_announce(_core, true, true, true));
    // No files: this server cannot stream them.
    XCTAssertEqualObjects(self.clipboardSent, @[ @"formats 13 8" ]);
    XCTAssertTrue(rdpcore_clipboard_announce(_core, false, false, false));
    XCTAssertEqualObjects(self.clipboardSent, @[ @"formats" ]);
}

- (void)testFilesAreOfferedWhenTheServerCanStreamThem {
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles | kNoFilePaths | kCanLock | kHugeFiles];
    const uint32_t files = rdpprobe_clipboard_file_format_id(_clip);
    XCTAssertNotEqual(files, 0u, @"winpr could not register FileGroupDescriptorW: files are never offered");
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"caps v2 flags 0x0000003E", @"formats" ]));
    XCTAssertTrue(rdpcore_clipboard_announce(_core, true, false, true));
    XCTAssertEqualObjects(self.clipboardSent, (@[ [NSString stringWithFormat:@"formats 13 %u:FileGroupDescriptorW", files] ]));
}

- (void)testRemoteTextIsFetchedBeforeAnythingElse {
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles | kCanLock];
    (void)self.clipboardSent;
    const uint32_t ids[] = { kDIBFormat, 0xC0FE, kTextFormat };
    const char *names[] = { NULL, "FileGroupDescriptorW", NULL };
    rdpprobe_clipboard_server_formats(_clip, ids, names, 3);
    // Text wins over files, so no lock is taken for them.
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"request 13" ]));
    XCTAssertEqualObjects(self.events, @[ @"formats text=1 image=1" ]);
    const uint8_t hi[] = { 'h', 0, 'i', 0, 0, 0 };
    rdpprobe_clipboard_server_data(_clip, true, hi, sizeof(hi));
    XCTAssertEqualObjects(self.events, @[ @"data 13 6" ]);
    XCTAssertEqualObjects(_events->data, [NSData dataWithBytes:hi length:sizeof(hi)]);
    XCTAssertEqualObjects(self.clipboardSent, @[]);
}

- (void)testAnImageIsFetchedAsDIBWhenOffered {
    [self attachClipboardWithServerFlags:kLongFormatNames];
    (void)self.clipboardSent;
    const uint32_t both[] = { kDIBV5Format, kDIBFormat };
    rdpprobe_clipboard_server_formats(_clip, both, NULL, 2);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"request 8" ]));
    const uint8_t dib[40] = { 40 };
    rdpprobe_clipboard_server_data(_clip, true, dib, sizeof(dib));
    XCTAssertEqualObjects(self.events, (@[ @"formats text=0 image=1", @"data 8 40" ]));

    const uint32_t onlyV5[] = { kDIBV5Format };
    rdpprobe_clipboard_server_formats(_clip, onlyV5, NULL, 1);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"request 17" ]));
}

- (void)testOneRequestAtATime {
    [self attachClipboardWithServerFlags:kLongFormatNames];
    (void)self.clipboardSent;
    const uint32_t text[] = { kTextFormat }, image[] = { kDIBFormat };
    rdpprobe_clipboard_server_formats(_clip, text, NULL, 1);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"request 13" ]));
    // The remote copies an image before the text has arrived: no second request yet.
    rdpprobe_clipboard_server_formats(_clip, image, NULL, 1);
    XCTAssertEqualObjects(self.clipboardSent, @[ @"list-response ok" ]);
    const uint8_t a[] = { 'a', 0, 0, 0 };
    rdpprobe_clipboard_server_data(_clip, true, a, sizeof(a));
    // The answer is the text's, and only then is the image asked for.
    XCTAssertEqualObjects(self.clipboardSent, @[ @"request 8" ]);
    const uint8_t dib[40] = { 40 };
    rdpprobe_clipboard_server_data(_clip, true, dib, sizeof(dib));
    XCTAssertEqualObjects(self.events, (@[ @"formats text=1 image=0", @"formats text=0 image=1", @"data 13 4", @"data 8 40" ]));
    XCTAssertEqualObjects(self.clipboardSent, @[]);
}

- (void)testAFailedAnswerStillEndsTheRequest {
    [self attachClipboardWithServerFlags:kLongFormatNames];
    (void)self.clipboardSent;
    const uint32_t text[] = { kTextFormat };
    rdpprobe_clipboard_server_formats(_clip, text, NULL, 1);
    rdpprobe_clipboard_server_data(_clip, false, NULL, 0);
    XCTAssertEqualObjects(self.events, @[ @"formats text=1 image=0" ]);
    (void)self.clipboardSent;
    rdpprobe_clipboard_server_formats(_clip, text, NULL, 1);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"request 13" ]));
}

- (NSData *)remoteFileList {
    RDPProbeFile files[2];
    memset(files, 0, sizeof(files));
    strcpy(files[0].name, "raport.pdf");
    files[0].hasSize = true;
    files[0].size = 5000000000ULL;      // over 4 GB
    strcpy(files[1].name, "poze");
    files[1].directory = true;
    uint32_t size = 0;
    uint8_t *bytes = rdpprobe_file_list(files, 2, &size);
    XCTAssertTrue(bytes != NULL);
    NSData *data = [NSData dataWithBytes:bytes length:size];
    free(bytes);
    return data;
}

- (void)testRemoteFilesAreLockedThenListed {
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles | kCanLock | kHugeFiles];
    (void)self.clipboardSent;
    const uint32_t ids[] = { 0xC0FE };
    const char *names[] = { "FileGroupDescriptorW" };
    rdpprobe_clipboard_server_formats(_clip, ids, names, 1);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"lock 1", @"request 49406" ]));
    NSData *list = self.remoteFileList;
    rdpprobe_clipboard_server_data(_clip, true, list.bytes, (uint32_t)list.length);
    XCTAssertEqualObjects(self.events, (@[ @"formats text=0 image=0", @"files 2 clip 1" ]));
    XCTAssertEqualObjects(_events->files, (@[ @"raport.pdf 5000000000", @"poze dir" ]));

    // A second copy takes a lock of its own; the first is the app's to release.
    rdpprobe_clipboard_server_formats(_clip, ids, names, 1);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"lock 2", @"request 49406" ]));
}

- (void)testNoLockWhenTheServerCannotKeepOne {
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles];
    (void)self.clipboardSent;
    const uint32_t ids[] = { 0xC0FE };
    const char *names[] = { "FileGroupDescriptorW" };
    rdpprobe_clipboard_server_formats(_clip, ids, names, 1);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"request 49406" ]));
    NSData *list = self.remoteFileList;
    rdpprobe_clipboard_server_data(_clip, true, list.bytes, (uint32_t)list.length);
    XCTAssertEqualObjects(self.events, (@[ @"formats text=0 image=0", @"files 2 clip 0" ]));
}

- (void)testARefusedLockIsNotHandedOn {
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles | kCanLock];
    (void)self.clipboardSent;
    rdpprobe_clipboard_refuse_locks(_clip, true);
    const uint32_t ids[] = { 0xC0FE };
    const char *names[] = { "FileGroupDescriptorW" };
    rdpprobe_clipboard_server_formats(_clip, ids, names, 1);
    NSData *list = self.remoteFileList;
    rdpprobe_clipboard_server_data(_clip, true, list.bytes, (uint32_t)list.length);
    XCTAssertEqualObjects(self.events, (@[ @"formats text=0 image=0", @"files 2 clip 0" ]));
}

- (void)testLockIdsSkipZero {
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles | kCanLock];
    (void)self.clipboardSent;
    rdpprobe_clipboard_set_last_lock_id(_clip, UINT32_MAX);
    const uint32_t ids[] = { 0xC0FE };
    const char *names[] = { "FileGroupDescriptorW" };
    rdpprobe_clipboard_server_formats(_clip, ids, names, 1);
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"list-response ok", @"lock 1", @"request 49406" ]));
}

- (void)testFileContentsAreAskedForBySizeThenByRange {
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles | kCanLock | kHugeFiles];
    (void)self.clipboardSent;
    // A size request ignores the position and length given: position 0, 8 bytes.
    XCTAssertTrue(rdpcore_clipboard_request_file_contents(_core, 7, 2, true, 999, 5, 0));
    XCTAssertTrue(rdpcore_clipboard_request_file_contents(_core, 8, 0, false, 0x100000010ULL, 4096, 3));
    XCTAssertEqualObjects(self.clipboardSent, (@[
        @"contents 7 index 2 size pos 0:0 count 8 clip -",
        @"contents 8 index 0 range pos 1:16 count 4096 clip 3",
    ]));
    const uint8_t size[8] = { 0x00, 0xF2, 0x05, 0x2A, 0x01, 0, 0, 0 };
    rdpprobe_clipboard_server_contents(_clip, 7, true, size, sizeof(size));
    rdpprobe_clipboard_server_contents(_clip, 8, false, NULL, 0);
    XCTAssertEqualObjects(self.events, (@[ @"contents 7 ok 8", @"contents 8 fail 0" ]));
    rdpcore_clipboard_unlock(_core, 0);
    rdpcore_clipboard_unlock(_core, 3);
    XCTAssertEqualObjects(self.clipboardSent, @[ @"unlock 3" ]);
}

- (void)testTheServerPastesTextFromTheMac {
    [self attachClipboardWithServerFlags:kLongFormatNames];
    (void)self.clipboardSent;
    rdpprobe_clipboard_server_wants(_clip, kTextFormat);
    XCTAssertEqualObjects(self.events, @[ @"wants 13" ]);
    const uint8_t x[] = { 'x', 0, 0, 0 };
    rdpcore_clipboard_provide(_core, x, sizeof(x));
    rdpcore_clipboard_provide(_core, NULL, 0);           // the app has nothing after all
    XCTAssertEqualObjects(self.clipboardSent, (@[ @"response ok 4", @"response fail 0" ]));
}

- (void)testWithoutAFilesHandlerTheServerIsToldThereAreNone {
    RDPCoreCallbacks cb = recording_callbacks();
    cb.onClipboardFilesRequested = NULL;
    [self make:defaults() callbacks:cb];
    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles];
    (void)self.clipboardSent;
    rdpprobe_clipboard_server_wants(_clip, rdpprobe_clipboard_file_format_id(_clip));
    XCTAssertEqualObjects(self.clipboardSent, @[ @"response fail 0" ]);
}

- (void)testTheServerPastesFilesFromTheMac {
    NSURL *copied = [self folder:@"copiat"];
    NSURL *sub = [self folder:@"copiat/sub"];
    XCTAssertTrue([[@"hello" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:[copied URLByAppendingPathComponent:@"a.txt"] atomically:NO]);
    XCTAssertTrue([[@"xyz" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:[sub URLByAppendingPathComponent:@"b.bin"] atomically:NO]);

    [self attachClipboardWithServerFlags:kLongFormatNames | kStreamFiles | kNoFilePaths | kHugeFiles];
    (void)self.clipboardSent;
    const uint32_t files = rdpprobe_clipboard_file_format_id(_clip);
    rdpprobe_clipboard_server_wants(_clip, files);
    XCTAssertEqualObjects(self.events, @[ @"wants files" ]);

    NSString *list = [NSString stringWithFormat:@"file://%@\r\nfile://%@\r\n",
                      [copied URLByAppendingPathComponent:@"a.txt"].path, sub.path];
    const char *uris = list.UTF8String;
    rdpcore_clipboard_provide_files(_core, uris, (uint32_t)strlen(uris));
    NSArray<NSString *> *sent = self.clipboardSent;
    XCTAssertEqual(sent.count, 1u);
    XCTAssertTrue([sent.firstObject hasPrefix:@"response ok "], @"%@", sent);

    uint32_t size = 0;
    const uint8_t *bytes = rdpprobe_clipboard_last_response(_clip, &size);
    RDPProbeFile parsed[8];
    const int n = rdpprobe_parse_file_list(bytes, size, parsed, 8);
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (int i = 0; i < n; i++)
        [names addObject:parsed[i].directory ? [@(parsed[i].name) stringByAppendingString:@" dir"]
                                             : [NSString stringWithFormat:@"%s %llu", parsed[i].name, parsed[i].size]];
    XCTAssertEqualObjects(names, (@[ @"a.txt 5", @"sub dir", @"sub\\b.bin 3" ]));

    // The remote reads them: FreeRDP's file helper answers from the files themselves.
    rdpprobe_clipboard_server_reads(_clip, 1, 0, true, 0, 0);
    XCTAssertEqualObjects(self.clipboardSent, @[ @"contents-response 1 ok 8" ]);
    const uint8_t *answer = rdpprobe_clipboard_last_contents(_clip, &size);
    XCTAssertEqual(size, 8u);
    if (size == 8) {
        uint64_t length = 0;
        memcpy(&length, answer, 8);
        XCTAssertEqual(length, 5ull);
    }
    rdpprobe_clipboard_server_reads(_clip, 2, 2, false, 1, 2);
    XCTAssertEqualObjects(self.clipboardSent, @[ @"contents-response 2 ok 2" ]);
    answer = rdpprobe_clipboard_last_contents(_clip, &size);
    XCTAssertEqualObjects([[NSString alloc] initWithBytes:answer length:size encoding:NSUTF8StringEncoding], @"yz");
}

- (void)testTheChannelClosingIsReported {
    [self attachClipboardWithServerFlags:kLongFormatNames];
    rdpprobe_clipboard_detach(_clip);
    _clip = NULL;
    XCTAssertEqualObjects(self.events, @[ @"closed" ]);
    XCTAssertFalse(rdpcore_clipboard_announce(_core, true, false, false));
}

// MARK: - Why a session ended

- (void)testEveryEndingWithASentence {
    NSDictionary<NSString *, NSString *> *table = @{
        @"FREERDP_ERROR_RPC_INITIATED_DISCONNECT": @"RDP.Reason.ByAdmin",
        @"FREERDP_ERROR_RPC_INITIATED_LOGOFF": @"RDP.Reason.LoggedOffByAdmin",
        @"FREERDP_ERROR_IDLE_TIMEOUT": @"RDP.Reason.IdleTimeout",
        @"FREERDP_ERROR_LOGON_TIMEOUT": @"RDP.Reason.LogonTimeout",
        @"FREERDP_ERROR_DISCONNECTED_BY_OTHER_CONNECTION": @"RDP.Reason.TakenOver",
        @"FREERDP_ERROR_SERVER_DENIED_CONNECTION": @"RDP.Reason.Denied",
        @"FREERDP_ERROR_SERVER_INSUFFICIENT_PRIVILEGES": @"RDP.Reason.NoRights",
        @"FREERDP_ERROR_SERVER_FRESH_CREDENTIALS_REQUIRED": @"RDP.Reason.FreshCredentials",
        @"FREERDP_ERROR_RPC_INITIATED_DISCONNECT_BY_USER": @"RDP.Reason.DisconnectedInside",
        @"FREERDP_ERROR_LOGOFF_BY_USER": @"RDP.Reason.SignedOut",
        @"FREERDP_ERROR_AUTHENTICATION_FAILED": @"RDP.Reason.BadCredentials",
        @"FREERDP_ERROR_CONNECT_LOGON_FAILURE": @"RDP.Reason.BadCredentials",
        @"FREERDP_ERROR_CONNECT_WRONG_PASSWORD": @"RDP.Reason.BadCredentials",
        @"FREERDP_ERROR_CONNECT_PASSWORD_EXPIRED": @"RDP.Reason.PasswordExpired",
        @"FREERDP_ERROR_CONNECT_PASSWORD_MUST_CHANGE": @"RDP.Reason.PasswordExpired",
        @"FREERDP_ERROR_CONNECT_ACCOUNT_DISABLED": @"RDP.Reason.AccountBlocked",
        @"FREERDP_ERROR_CONNECT_ACCOUNT_RESTRICTION": @"RDP.Reason.AccountBlocked",
        @"FREERDP_ERROR_CONNECT_ACCOUNT_LOCKED_OUT": @"RDP.Reason.AccountBlocked",
        @"FREERDP_ERROR_DNS_NAME_NOT_FOUND": @"RDP.Reason.HostNotFound",
        @"FREERDP_ERROR_CONNECT_FAILED": @"RDP.Reason.Unreachable",
        @"FREERDP_ERROR_CONNECT_TRANSPORT_FAILED": @"RDP.Reason.Unreachable",
        @"FREERDP_ERROR_TLS_CONNECT_FAILED": @"RDP.Reason.TLS",
    };
    for (NSString *name in table) {
        const uint32_t code = rdpprobe_error_code(name.UTF8String);
        XCTAssertNotEqual(code, UINT32_MAX, @"%@", name);
        const char *key = rdpprobe_reason_key(code);
        XCTAssertEqualObjects(key ? @(key) : nil, table[name], @"%@", name);
    }
}

- (void)testOtherEndingsFallBackToFreeRDPsWording {
    for (NSString *name in @[ @"FREERDP_ERROR_SUCCESS", @"FREERDP_ERROR_PRE_CONNECT_FAILED",
                              @"FREERDP_ERROR_SECURITY_NEGO_CONNECT_FAILED" ]) {
        const uint32_t code = rdpprobe_error_code(name.UTF8String);
        XCTAssertNotEqual(code, UINT32_MAX, @"%@", name);
        XCTAssertTrue(rdpprobe_reason_key(code) == NULL, @"%@", name);
    }
}

@end
