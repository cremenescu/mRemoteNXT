/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// What the diagnostic logs leave out (App/LogPrivacy.c), message by message; the logs of whole
// sessions are in RDPSessionTests and VNCEngineTests. Every name and address here is invented.

#import <XCTest/XCTest.h>
#include <mach-o/dyld.h>

#include "LogPrivacy.h"
#include "RDPProbe.h"
#include "VNCCore.h"

@interface LogPrivacyTests : XCTestCase
@end

@implementation LogPrivacyTests

- (void)setUp {
    rdpprobe_forget_log_names();
}

- (void)tearDown {
    logprivacy_set_hidden(LOGPRIVACY_RDP, true, true);
    logprivacy_set_hidden(LOGPRIVACY_VNC, true, true);
    rdpprobe_forget_log_names();
}

/// A message as the RDP log has it, made from that printf format.
- (NSString *)log:(NSString *)text from:(const char *)format {
    return [self log:text from:format in:LOGPRIVACY_RDP];
}

- (NSString *)log:(NSString *)text from:(const char *)format in:(LogPrivacyLog)log {
    char *buffer = NULL;
    size_t size = 0;
    FILE *out = open_memstream(&buffer, &size);
    const int written = logprivacy_write(log, out, text.UTF8String, format);
    fclose(out);
    XCTAssertEqual(written, (int)size);
    NSString *line = [[NSString alloc] initWithBytes:buffer length:size encoding:NSUTF8StringEncoding];
    free(buffer);
    return line;
}

/// Each pair is a message and what the log has of it, when all that is known is that it has
/// text in it.
- (void)expect:(NSArray<NSArray<NSString *> *> *)lines {
    for (NSArray<NSString *> *line in lines)
        XCTAssertEqualObjects([self log:line[0] from:"%s"], line[1]);
}

// MARK: - The account

- (void)testTheAccountIsLeftOutWhateverTheSettings {
    NSArray *lines = @[
        // The form for old clients, and names with the characters a value ends at.
        @[ @"LogonInfoV1: SessionId: 0x00000002 UserName: [a]b] Domain: [c]d]",
           @"LogonInfoV1: SessionId: 0x00000002 UserName: [<hidden>] Domain: [<hidden>]" ],
        @[ @"Logon Info V1 [c]d\\a [b] [2]]", @"Logon Info V1 [<hidden> [2]]" ],
        // The library cuts this one short when the names are long.
        @[ @"Logon Info V2 [LONG-DOMAIN\\long.na", @"Logon Info V2 [<hidden>" ],
        @[ @"Username: someone invalid", @"Username: <hidden> invalid" ],
        @[ @"Domain: SOMEWHERE invalid", @"Domain: <hidden> invalid" ],
        @[ @"[3] Set-Cookie: session=1a2b3c; path=/", @"[3] Set-Cookie: <hidden>" ],
        @[ @"[3] set-cookie: session=1a2b3c; path=/", @"[3] set-cookie: <hidden>" ],
        @[ @"[3] Location: https://login.example.test/?user=someone", @"[3] Location: <hidden>" ],
        @[ @"[4] WWW-Authenticate: NTLM TlRMTVNTUAAC", @"[4] WWW-Authenticate: NTLM <hidden>" ],
        @[ @"[4] WWW-Authenticate: Negotiate oYIBCzCC", @"[4] WWW-Authenticate: Negotiate <hidden>" ],
        @[ @"[5] WWW-Authenticate: Basic realm=\"SOMEWHERE\"", @"[5] WWW-Authenticate: Basic realm=\"<hidden>\"" ],
        // Nothing private in these.
        @[ @"Logon Extended Info [cookie: TRUE, LogonId: 2, errorInfo: FALSE, notifyType: 0, notifyData: 0]",
           @"Logon Extended Info [cookie: TRUE, LogonId: 2, errorInfo: FALSE, notifyType: 0, notifyData: 0]" ],
        @[ @"[1] WWW-Authenticate: Negotiate", @"[1] WWW-Authenticate: Negotiate" ],
        @[ @"[2] WWW-Authenticate: NTLM", @"[2] WWW-Authenticate: NTLM" ],
    ];
    [self expect:lines];
    logprivacy_set_hidden(LOGPRIVACY_RDP, false, false);
    [self expect:lines];
    // Written as numbers: there is no text in the message.
    XCTAssertEqualObjects([self log:@"LogonId: 7 ArcRandomBits: 1A2B3C4D" from:"LogonId: %u ArcRandomBits: %02X%02X%02X%02X"],
                          @"LogonId: 7 ArcRandomBits: <hidden>");
}

/// The words the account is found by stay whole, even when a server has one of them for a name.
- (void)testAServerCalledDomainDoesNotUncoverTheDomain {
    logprivacy_add_server("domain");
    logprivacy_add_server("username");
    [self expect:@[
        @[ @"LogonInfoV2: SessionId: 0x00000002 UserName: [a] Domain: [b]",
           @"LogonInfoV2: SessionId: 0x00000002 UserName: [<hidden>] Domain: [<hidden>]" ],
        @[ @"Domain: SOMEWHERE invalid", @"Domain: <hidden> invalid" ],
    ]];
}

// MARK: - The messages known to have a name in them

/// FreeRDP's client libraries, as the tests have them loaded.
static NSData *library(void) {
    NSMutableData *all = [NSMutableData data];
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        NSString *path = @(_dyld_get_image_name(i)), *name = path.lastPathComponent;
        if ([name hasPrefix:@"libfreerdp3"] || [name hasPrefix:@"libfreerdp-client3"] || [name hasPrefix:@"libwinpr3"])
            [all appendData:[NSData dataWithContentsOfFile:path]];
    }
    return all;
}

static NSString *source(NSString *path) {
    NSURL *root = [[[[NSURL fileURLWithPath:@(__FILE__)] URLByDeletingLastPathComponent]
        URLByDeletingLastPathComponent] URLByDeletingLastPathComponent];
    return [NSString stringWithContentsOfURL:[root URLByAppendingPathComponent:path]
                                    encoding:NSUTF8StringEncoding
                                       error:NULL];
}

/// They are matched word for word. A message that an update words differently would have its
/// names in the log again, so it fails here: look up the new wording in the library's source.
- (void)testEachOfThemIsStillWordedThatWay {
    NSData *libraries = library();
    NSString *engine = [source(@"App/RDP/RDPCore.c") stringByAppendingString:source(@"App/RDP/RDPSound.c")];
    NSString *vnc = source(@"Vendor/libvncclient/src/libvncclient/rfbclient.c");
    const char *format, *values;
    int count = 0;
    for (; rdpprobe_log_message(count, &format, &values); count++) {
        NSMutableData *text = [NSMutableData dataWithLength:1];   // a string of its own: \0format\0
        [text appendBytes:format length:strlen(format) + 1];
        const BOOL inLibrary = [libraries rangeOfData:text options:0 range:NSMakeRange(0, libraries.length)].length > 0;
        const BOOL inEngine = [engine containsString:[NSString stringWithFormat:@"\"%s\"", format]];
        NSString *inC = [@(format) stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
        const BOOL inVNC = [vnc containsString:[NSString stringWithFormat:@"rfbClientLog(\"%@\\n\",", inC]];
        XCTAssertTrue(inLibrary || inEngine || inVNC, @"nobody writes \"%s\"", format);
    }
    XCTAssertGreaterThan(count, 40);
}

/// Every one of them, with names that have in them the very words that come next in the message.
- (void)testTheNamesInEachOfThemAreLeftOut {
    const char *format, *values;
    for (int i = 0; rdpprobe_log_message(i, &format, &values); i++) {
        rdpprobe_forget_log_names();
        NSMutableString *text = [NSMutableString string], *hidden = [NSMutableString string],
                        *shown = [NSMutableString string];
        NSCountedSet<NSString *> *kinds = [NSCountedSet set];
        NSUInteger v = 0;
        for (const char *p = format; *p;) {
            const char *next = p + strcspn(p, "%");
            NSString *words = [[NSString alloc] initWithBytes:p length:(NSUInteger)(next - p) encoding:NSUTF8StringEncoding];
            [text appendString:words];
            [hidden appendString:words];
            [shown appendString:words];
            if (!*next) break;
            p = next + strcspn(next, "dsux") + 1;
            XCTAssertLessThan(v, strlen(values), @"%s", format);
            const char mark = values[v++];
            NSString *value = mark == '-' ? (p[-1] == 's' ? @"word" : @"7")
                                          : [NSString stringWithFormat:@"x%lu%.*sy", v, (int)strcspn(p, "%"), p];
            NSString *kind = @{ @'s': @"server", @'n': @"server", @'f': @"file", @'d': @"folder",
                                @'o': @"sound output" }[@(mark)];
            NSString *label = mark == 'a' ? @"<hidden>" : value;
            [text appendString:value];
            [shown appendString:label];
            if (kind) {
                [kinds addObject:kind];
                label = [NSString stringWithFormat:@"<%@ %lu>", kind, [kinds countForObject:kind]];
            }
            [hidden appendString:label];
        }
        XCTAssertEqual(v, strlen(values), @"%s", format);
        XCTAssertNotEqualObjects(text, hidden);
        XCTAssertEqualObjects([self log:text from:format], hidden);
        logprivacy_set_hidden(LOGPRIVACY_RDP, false, false);
        XCTAssertEqualObjects([self log:text from:format], shown);
        logprivacy_set_hidden(LOGPRIVACY_RDP, true, true);
    }
}

// MARK: - Servers

- (void)testAServerIsFoundInEveryMessageUnderTheSameNumber {
    logprivacy_add_server("srv1.example.test");
    logprivacy_add_server("gw");
    logprivacy_add_server("localhost");
    logprivacy_add_server("10.0.0.5");
    logprivacy_add_server("");
    logprivacy_add_server(NULL);
    [self expect:@[
        // The first one that comes up is number 1.
        @[ @"through gw, then srv1.example.test:3389", @"through <server 1>, then <server 2>:3389" ],
        @[ @"SRV1.Example.Test and GW.", @"<server 2> and <server 1>." ],
        // With the dots around it, it is another name.
        @[ @"at gw.example.test, at www.gw", @"at <server 3>, at <server 4>" ],
        // Only as a word.
        @[ @"gw2 my-gw gw_old srv1.example.testing egw", @"gw2 my-gw gw_old srv1.example.testing egw" ],
        // This Mac is nothing to hide.
        @[ @"localhost", @"localhost" ],
    ]];
    // One that a listed message names is known from there on.
    XCTAssertEqualObjects([self log:@"TargetFQDN: srv7.example.test" from:"TargetFQDN: %s"], @"TargetFQDN: <server 5>");
    [self expect:@[ @[ @"now at srv7.example.test", @"now at <server 5>" ] ]];
}

- (void)testTheServersOfASessionAreKnown {
    RDPCoreCallbacks none = {0};
    RDPCore *core = rdpcore_create("srv1.example.test", 3389, "someone", "SOMEWHERE", "", 800, 600, 100, NULL, 0, none, NULL);
    rdpcore_set_gateway(core, "gw.example.test", 443, 1, true, "", "", "");
    const VNCCoreConfig config = { .host = "vnc.example.test" };
    const VNCCoreCallbacks nothing = {0};
    VNCCore *vnc = vnccore_create(&config, nothing, NULL);
    // The gateway first: the engine's own line about it may have been written already.
    [self expect:@[ @[ @"gw.example.test to srv1.example.test and vnc.example.test",
                       @"<server 1> to <server 2> and <server 3>" ] ]];
    vnccore_free(vnc);
    rdpcore_free(core);
}

/// With the newline at its end, as LibVNCClient has the format.
static const char *const kDesktopName = "Desktop name \"%s\"\n", *const kRefused = "VNC connection failed: %s\n";

- (void)testWhatAVNCServerCallsItselfIsHiddenWhole {
    for (NSArray<NSString *> *name in @[
             // The way UltraVNC makes its own, with two addresses, and TigerVNC.
             @[ @"invented ( 10.0.0.5\n10.0.0.6 ) - service mode", @"<server 1>" ],
             @[ @"invented:1 (someone)", @"<server 2>" ],
             @[ @"a \"b\" c", @"<server 3>" ],
             @[ @"Invented:1 (Someone)", @"<server 2>" ],
             @[ @"10.0.0.5", @"<private IPv4 1>" ],
             @[ @"localhost", @"localhost" ],
             @[ @"", @"" ],
         ]) {
        NSString *message = [NSString stringWithFormat:@"Desktop name \"%@\"", name[0]];
        NSString *hidden = [NSString stringWithFormat:@"Desktop name \"%@\"", name[1]];
        XCTAssertEqualObjects([self log:message from:kDesktopName in:LOGPRIVACY_VNC], hidden);
    }
}

/// It may be any word at all, so it is not looked for in the other messages, unless it is where
/// a session goes.
- (void)testAWordAVNCServerCallsItselfStaysInTheOtherMessages {
    NSString *refused = @"VNC connection failed: the desktop is locked";
    XCTAssertEqualObjects([self log:@"Desktop name \"desktop\"" from:kDesktopName in:LOGPRIVACY_VNC],
                          @"Desktop name \"<server 1>\"");
    XCTAssertEqualObjects([self log:refused from:kRefused in:LOGPRIVACY_VNC], refused);
    logprivacy_add_server("desktop");
    XCTAssertEqualObjects([self log:refused from:kRefused in:LOGPRIVACY_VNC],
                          @"VNC connection failed: the <server 1> is locked");
}

- (void)testAServerHasTheSameNumberInBothLogs {
    XCTAssertEqualObjects([self log:@"Desktop name \"elsewhere\"" from:kDesktopName in:LOGPRIVACY_VNC],
                          @"Desktop name \"<server 1>\"");
    XCTAssertEqualObjects([self log:@"TargetFQDN: srv1.example.test" from:"TargetFQDN: %s"], @"TargetFQDN: <server 2>");
    XCTAssertEqualObjects([self log:@"Desktop name \"srv1.example.test\"" from:kDesktopName in:LOGPRIVACY_VNC],
                          @"Desktop name \"<server 2>\"");
    XCTAssertEqualObjects([self log:@"VNC connection failed: srv1.example.test is at 10.0.0.5" from:kRefused in:LOGPRIVACY_VNC],
                          @"VNC connection failed: <server 2> is at <private IPv4 1>");
}

- (void)testAddresses {
    [self expect:@[
        @[ @"10.0.0.5, 192.168.1.20:3389, 172.16.0.1, 100.64.0.1, 169.254.0.1",
           @"<private IPv4 1>, <private IPv4 2>:3389, <private IPv4 3>, <private IPv4 4>, <private IPv4 5>" ],
        @[ @"203.0.113.7, 172.32.0.1, 100.128.0.1", @"<public IPv4 1>, <public IPv4 2>, <public IPv4 3>" ],
        @[ @"fd00::5 fe80::5%en0 [2001:db8::5]:3389", @"<private IPv6 1> <private IPv6 2>%en0 [<public IPv6 1>]:3389" ],
        @[ @"10.0.0.5. (10.0.0.5) 10.0.0.5/8", @"<private IPv4 1>. (<private IPv4 1>) <private IPv4 1>/8" ],
        @[ @"10.0.0.5: host:10.0.0.5 3:10.0.0.5", @"<private IPv4 1>: host:<private IPv4 1> 3:<private IPv4 1>" ],
        @[ @"10.0.0.5-10.0.0.6", @"<private IPv4 1>-<private IPv4 6>" ],
    ]];
    // This Mac, versions, OIDs, a MAC address, the time and other things with dots or colons.
    for (NSString *text in @[ @"127.0.0.1:3389", @"[::1]:3389", @"0.0.0.0", @"::", @"v1.2.3.4", @"1.2.3", @"10.0.26100.1",
                              @"1.2.840.113554.1.2.2", @"256.1.1.1", @"00:1a:2b:3c:4d:5e", @"12:34:56", @"a::b::c", @"..." ])
        [self expect:@[ @[ text, text ] ]];
    // Written as numbers.
    XCTAssertEqualObjects([self log:@"at 10.0.0.5" from:"at %u.%u.%u.%u"], @"at <private IPv4 1>");
}

// MARK: - Files

- (void)testTheHomeFolderIsATilde {
    NSString *home = @(getenv("HOME") ?: "");
    setenv("HOME", "/Users/invented", 1);
    [self expect:@[
        @[ @"/Users/invented/Library/x, /users/INVENTED/y", @"~/Library/x, ~/y" ],
        @[ @"in /Users/invented.", @"in ~." ],
        @[ @"/Users/invented2/x /Users/invented.old/x", @"/Users/invented2/x /Users/invented.old/x" ],
    ]];
    // Part of a name that is hidden whole.
    XCTAssertEqualObjects([self log:@"failed to open file /Users/invented/a b.txt" from:"failed to open file %s"],
                          @"failed to open file <file 1>");
    setenv("HOME", home.UTF8String, 1);
}

- (void)testAFileKeepsItsNumberAsLongAsThereIsRoom {
    for (int round = 0; round < 2; round++) {
        for (int i = 1; i <= 1001; i++) {
            NSString *text = [NSString stringWithFormat:@"failed to open file %d.txt", i];
            NSString *label = i <= 1000 ? [NSString stringWithFormat:@"<file %d>", i] : @"<file>";
            XCTAssertEqualObjects([self log:text from:"failed to open file %s"],
                                  [@"failed to open file " stringByAppendingString:label]);
        }
    }
}

- (void)testEachSettingHidesItsOwn {
    NSString *connect = @"connecting to srv1.example.test 3389", *open = @"failed to open file a.txt";
    const char *connectFormat = "connecting to %s %d", *openFormat = "failed to open file %s";
    logprivacy_set_hidden(LOGPRIVACY_RDP, true, false);
    XCTAssertEqualObjects([self log:connect from:connectFormat], @"connecting to <server 1> 3389");
    XCTAssertEqualObjects([self log:open from:openFormat], open);
    logprivacy_set_hidden(LOGPRIVACY_RDP, false, true);
    XCTAssertEqualObjects([self log:connect from:connectFormat], connect);
    XCTAssertEqualObjects([self log:open from:openFormat], @"failed to open file <file 1>");
    [self expect:@[ @[ @"srv1.example.test is 10.0.0.5", @"srv1.example.test is 10.0.0.5" ] ]];
    // The VNC log has its own.
    NSString *name = @"Desktop name \"srv2 (someone)\"", *hidden = @"Desktop name \"<server 2>\"";
    XCTAssertEqualObjects([self log:name from:kDesktopName in:LOGPRIVACY_VNC], hidden);
    logprivacy_set_hidden(LOGPRIVACY_RDP, true, true);
    logprivacy_set_hidden(LOGPRIVACY_VNC, false, true);
    XCTAssertEqualObjects([self log:name from:kDesktopName in:LOGPRIVACY_VNC], name);
    XCTAssertEqualObjects([self log:connect from:connectFormat], @"connecting to <server 1> 3389");
    // What someone types into the chat is in neither.
    XCTAssertEqualObjects([self log:@"Received TextChat \"hello\"" from:"Received TextChat \"%s\"\n" in:LOGPRIVACY_VNC],
                          @"Received TextChat \"<hidden>\"");
}

@end
