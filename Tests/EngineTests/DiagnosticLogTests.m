/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// The RDP diagnostic log rotates instead of growing for ever: at its limit the current file
// becomes mRemoteNXT.1.log, the older ones move up a number, only three are kept, and each is
// gzipped in the background into mRemoteNXT.<n>.log.gz. The tests lower the limit to a few
// hundred bytes and write through FreeRDP's own logging.

#import <XCTest/XCTest.h>
#include <zlib.h>

#include "RDPProbe.h"

@interface DiagnosticLogTests : XCTestCase
@end

@implementation DiagnosticLogTests {
    NSString *_dir;
    uint32_t _level;
}

- (void)setUp {
    _level = rdpprobe_log_level();
    _dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:_dir
                                          withIntermediateDirectories:YES
                                                           attributes:nil
                                                                error:NULL]);
}

- (void)tearDown {
    rdpcore_set_diagnostic_logging(0, NULL);
    XCTAssertTrue(rdpcore_diagnostic_log_wait_idle(30));
    rdpprobe_set_log_limit(0);
    rdpprobe_set_log_level(_level);
    [NSFileManager.defaultManager removeItemAtPath:_dir error:NULL];
}

- (NSString *)path:(NSString *)name {
    return [_dir stringByAppendingPathComponent:name];
}

/// The text of a file, decompressed first if it is a .gz.
- (NSString *)read:(NSString *)name {
    if (![name hasSuffix:@".gz"])
        return [NSString stringWithContentsOfFile:[self path:name] encoding:NSUTF8StringEncoding error:NULL];
    gzFile in = gzopen([self path:name].fileSystemRepresentation, "rb");
    if (!in) return nil;
    NSMutableData *data = [NSMutableData data];
    char buffer[4096];
    int n;
    while ((n = gzread(in, buffer, sizeof buffer)) > 0)
        [data appendBytes:buffer length:(NSUInteger)n];
    int closed = gzclose(in);
    if (n < 0 || closed != Z_OK) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

/// gzread passes a plain file through as it is, so the magic number is what tells.
- (BOOL)isGzip:(NSString *)name {
    NSData *head = [[NSFileHandle fileHandleForReadingAtPath:[self path:name]] readDataOfLength:2];
    const unsigned char *bytes = head.bytes;
    return head.length == 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;
}

- (void)write:(NSString *)text to:(NSString *)name {
    XCTAssertTrue([text writeToFile:[self path:name] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}

- (void)writeGz:(NSString *)text to:(NSString *)name {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    gzFile out = gzopen([self path:name].fileSystemRepresentation, "wb");
    XCTAssertTrue(out != NULL);
    XCTAssertEqual(gzwrite(out, data.bytes, (unsigned)data.length), (int)data.length);
    XCTAssertEqual(gzclose(out), Z_OK);
}

- (NSDate *)modified:(NSString *)name {
    return [[NSFileManager.defaultManager attributesOfItemAtPath:[self path:name] error:NULL] fileModificationDate];
}

- (NSArray<NSString *> *)files {
    return [[NSFileManager.defaultManager contentsOfDirectoryAtPath:_dir error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];
}

/// The numbers of the "entry N" lines in a file, in the order they were written.
- (NSArray<NSNumber *> *)entriesIn:(NSString *)name {
    NSRegularExpression *entry = [NSRegularExpression regularExpressionWithPattern:@"entry (\\d+) "
                                                                           options:0
                                                                             error:NULL];
    NSString *text = [self read:name] ?: @"";
    NSMutableArray<NSNumber *> *numbers = [NSMutableArray array];
    for (NSTextCheckingResult *m in [entry matchesInString:text options:0 range:NSMakeRange(0, text.length)])
        [numbers addObject:@([text substringWithRange:[m rangeAtIndex:1]].integerValue)];
    return numbers;
}

/// Every entry from the oldest file to the current one; fails where one does not follow on
/// from the one before, and returns them for the caller to check the last.
- (NSArray<NSNumber *> *)allEntriesFrom:(NSArray<NSString *> *)names {
    NSMutableArray<NSNumber *> *all = [NSMutableArray array];
    for (NSString *name in names) {
        NSArray<NSNumber *> *entries = [self entriesIn:name];
        XCTAssertGreaterThan(entries.count, (NSUInteger)0, @"%@", name);
        [all addObjectsFromArray:entries];
    }
    for (NSUInteger i = 1; i < all.count; i++)
        XCTAssertEqual(all[i].integerValue, all[i - 1].integerValue + 1, @"after entry %@", all[i - 1]);
    return all;
}

- (NSString *)entry:(int)i {
    NSString *padding = [@"" stringByPaddingToLength:60 withString:@"x" startingAtIndex:0];
    return [NSString stringWithFormat:@"entry %d %@", i, padding];
}

- (void)testRotatesAtTheLimitAndKeepsThreeOldFilesCompressed {
    // A file the rotation does not own stays as it is.
    [self write:@"kept\n" to:@"mRemoteNXT.prev.log"];
    rdpprobe_set_log_limit(1000);
    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    for (int i = 0; i < 100; i++) {
        rdpprobe_log([self entry:i].UTF8String);
        // At a session's pace each compression is over before the next file fills up.
        XCTAssertTrue(rdpcore_diagnostic_log_wait_idle(30));
    }
    rdpcore_set_diagnostic_logging(0, NULL);

    NSArray<NSString *> *old = @[ @"mRemoteNXT.3.log.gz", @"mRemoteNXT.2.log.gz", @"mRemoteNXT.1.log.gz" ];
    XCTAssertEqualObjects(self.files, (@[ @"mRemoteNXT.1.log.gz", @"mRemoteNXT.2.log.gz", @"mRemoteNXT.3.log.gz",
                                          @"mRemoteNXT.log", @"mRemoteNXT.prev.log" ]));
    XCTAssertEqualObjects([self read:@"mRemoteNXT.prev.log"], @"kept\n");
    for (NSString *name in old)
        XCTAssertTrue([self isGzip:name], @"%@", name);

    // Oldest to newest, the entries run on from one file to the next without a gap, and the
    // last one written is in the current file.
    NSArray<NSNumber *> *all = [self allEntriesFrom:[old arrayByAddingObject:@"mRemoteNXT.log"]];
    XCTAssertEqualObjects(all.lastObject, @99);

    // A full file stops at the line that took it over the limit.
    for (NSString *name in old) {
        NSUInteger size = [[self read:name] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        XCTAssertGreaterThanOrEqual(size, (NSUInteger)1000, @"%@", name);
        XCTAssertLessThan(size, (NSUInteger)1500, @"%@", name);
    }
}

- (void)testLinesWrittenWhileTheCompressorWorksAreNeitherLostNorRepeated {
    rdpprobe_set_log_limit(1000);
    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    // Turning the log on starts the compressor for whatever an earlier run left. With nothing
    // to do it is soon idle, but on a busy machine it may not be done when all 300 lines are
    // in, and then nothing rotates at all.
    XCTAssertTrue(rdpcore_diagnostic_log_wait_idle(30));
    // No waiting from here on: a full file goes on growing until the compressor is done with
    // the last one, and rotates at the first line after that.
    for (int i = 0; i < 300; i++)
        rdpprobe_log([self entry:i].UTF8String);
    XCTAssertTrue(rdpcore_diagnostic_log_wait_idle(30));
    rdpcore_set_diagnostic_logging(0, NULL);

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *name in @[ @"mRemoteNXT.3.log.gz", @"mRemoteNXT.2.log.gz", @"mRemoteNXT.1.log.gz" ]) {
        if (![self.files containsObject:name]) continue;
        XCTAssertTrue([self isGzip:name], @"%@", name);
        [names addObject:name];
    }
    XCTAssertGreaterThan(names.count, (NSUInteger)0);
    [names addObject:@"mRemoteNXT.log"];
    // Nothing plain or half-written is left next to them.
    NSMutableArray<NSString *> *rest = [self.files mutableCopy];
    [rest removeObjectsInArray:names];
    XCTAssertEqualObjects(rest, @[]);

    // The current file is empty when the last line written is the one that rotated it.
    if ([self entriesIn:@"mRemoteNXT.log"].count == 0) [names removeLastObject];
    NSArray<NSNumber *> *all = [self allEntriesFrom:names];
    XCTAssertEqualObjects(all.lastObject, @299);
}

- (void)testAFullLogFromBeforeIsMovedAsideAndCompressedWhenLoggingStarts {
    NSString *old = [@"" stringByPaddingToLength:5000 withString:@"old\n" startingAtIndex:0];
    [self write:old to:@"mRemoteNXT.log"];
    NSDate *written = [NSDate dateWithTimeIntervalSince1970:1000000000];
    XCTAssertTrue([NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: written }
                                                 ofItemAtPath:[self path:@"mRemoteNXT.log"]
                                                        error:NULL]);
    rdpprobe_set_log_limit(1000);
    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    rdpprobe_log("entry 0 new");
    XCTAssertTrue(rdpcore_diagnostic_log_wait_idle(30));
    rdpcore_set_diagnostic_logging(0, NULL);

    XCTAssertEqualObjects(self.files, (@[ @"mRemoteNXT.1.log.gz", @"mRemoteNXT.log" ]));
    XCTAssertTrue([self isGzip:@"mRemoteNXT.1.log.gz"]);
    XCTAssertEqualObjects([self read:@"mRemoteNXT.1.log.gz"], old);
    // It keeps the date of its last line, not the date it was compressed.
    XCTAssertEqualObjects([self modified:@"mRemoteNXT.1.log.gz"], written);
    XCTAssertEqualObjects([self entriesIn:@"mRemoteNXT.log"], @[ @0 ]);
}

- (void)testWhatAQuitLeftHalfDoneIsFinishedWhenLoggingStarts {
    // Quit in the middle of the compression.
    [self write:@"entry 7 cut short\n" to:@"mRemoteNXT.1.log"];
    [self write:@"half a gzip" to:@"mRemoteNXT.1.log.gz.part"];
    // The same, then a rotation moved the plain file on and left the half-written one.
    [self writeGz:@"entry 6 compressed\n" to:@"mRemoteNXT.2.log.gz"];
    [self write:@"half a gzip" to:@"mRemoteNXT.2.log.gz.part"];
    // Quit after the compressed file took its place, before the plain one was deleted.
    [self writeGz:@"entry 5 compressed\n" to:@"mRemoteNXT.3.log.gz"];
    [self write:@"entry 5 compressed\n" to:@"mRemoteNXT.3.log"];

    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    XCTAssertTrue(rdpcore_diagnostic_log_wait_idle(30));
    rdpcore_set_diagnostic_logging(0, NULL);

    XCTAssertEqualObjects(self.files, (@[ @"mRemoteNXT.1.log.gz", @"mRemoteNXT.2.log.gz", @"mRemoteNXT.3.log.gz",
                                          @"mRemoteNXT.log" ]));
    for (NSString *name in @[ @"mRemoteNXT.1.log.gz", @"mRemoteNXT.2.log.gz", @"mRemoteNXT.3.log.gz" ])
        XCTAssertTrue([self isGzip:name], @"%@", name);
    XCTAssertEqualObjects([self read:@"mRemoteNXT.1.log.gz"], @"entry 7 cut short\n");
    XCTAssertEqualObjects([self read:@"mRemoteNXT.2.log.gz"], @"entry 6 compressed\n");
    XCTAssertEqualObjects([self read:@"mRemoteNXT.3.log.gz"], @"entry 5 compressed\n");
}

/// What RDPSessionTests cannot have the library say: its test server never does these.
- (void)testPrivateValuesAreCutOutAndTheRestOfTheLineStays {
    NSArray<NSArray<NSString *> *> *lines = @[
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
        @[ @"[4] WWW-Authenticate: NTLM TlRMTVNTUAAC", @"[4] WWW-Authenticate: NTLM <hidden>" ],
        @[ @"[4] WWW-Authenticate: Negotiate oYIBCzCC", @"[4] WWW-Authenticate: Negotiate <hidden>" ],
        // Nothing private in these.
        @[ @"Logon Extended Info [cookie: TRUE, LogonId: 2, errorInfo: FALSE, notifyType: 0, notifyData: 0]",
           @"Logon Extended Info [cookie: TRUE, LogonId: 2, errorInfo: FALSE, notifyType: 0, notifyData: 0]" ],
        @[ @"[1] WWW-Authenticate: Negotiate", @"[1] WWW-Authenticate: Negotiate" ],
        @[ @"[2] WWW-Authenticate: NTLM", @"[2] WWW-Authenticate: NTLM" ],
    ];
    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    for (NSArray<NSString *> *line in lines) rdpprobe_log(line[0].UTF8String);
    rdpcore_set_diagnostic_logging(0, NULL);

    NSArray<NSString *> *written = [[self read:@"mRemoteNXT.log"] componentsSeparatedByString:@"\n"];
    XCTAssertEqual(written.count, lines.count + 1);   // the last one ends the file
    for (NSUInteger i = 0; i < lines.count && i < written.count; i++) {
        NSRange prefix = [written[i] rangeOfString:@"[rdpprobe_log]: "];
        XCTAssertNotEqual(prefix.location, (NSUInteger)NSNotFound, @"%@", written[i]);
        if (prefix.length) XCTAssertEqualObjects([written[i] substringFromIndex:NSMaxRange(prefix)], lines[i][1]);
    }
}

- (void)testALogUnderTheLimitIsContinuedAndNothingIsWrittenWhileOff {
    [self write:@"entry 0 earlier\n" to:@"mRemoteNXT.log"];
    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    rdpprobe_log("entry 1 later");
    rdpcore_set_diagnostic_logging(0, NULL);
    rdpprobe_log("entry 2 while off");

    XCTAssertEqualObjects(self.files, @[ @"mRemoteNXT.log" ]);
    XCTAssertEqualObjects([self entriesIn:@"mRemoteNXT.log"], (@[ @0, @1 ]));
}

@end
