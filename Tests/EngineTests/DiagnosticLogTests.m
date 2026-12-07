/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// The RDP diagnostic log rotates instead of growing for ever: at its limit the current file
// becomes mRemoteNXT.1.log, the older ones move up a number, and only three are kept. The
// tests lower the limit to a few hundred bytes and write through FreeRDP's own logging.

#import <XCTest/XCTest.h>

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
    rdpprobe_set_log_limit(0);
    rdpprobe_set_log_level(_level);
    [NSFileManager.defaultManager removeItemAtPath:_dir error:NULL];
}

- (NSString *)path:(NSString *)name {
    return [_dir stringByAppendingPathComponent:name];
}

- (NSString *)read:(NSString *)name {
    return [NSString stringWithContentsOfFile:[self path:name] encoding:NSUTF8StringEncoding error:NULL];
}

- (void)write:(NSString *)text to:(NSString *)name {
    XCTAssertTrue([text writeToFile:[self path:name] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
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

- (void)testRotatesAtTheLimitAndKeepsThreeOldFiles {
    // A file the rotation does not own stays as it is.
    [self write:@"kept\n" to:@"mRemoteNXT.prev.log"];
    rdpprobe_set_log_limit(1000);
    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    NSString *padding = [@"" stringByPaddingToLength:60 withString:@"x" startingAtIndex:0];
    for (int i = 0; i < 100; i++)
        rdpprobe_log([NSString stringWithFormat:@"entry %d %@", i, padding].UTF8String);
    rdpcore_set_diagnostic_logging(0, NULL);

    XCTAssertEqualObjects(self.files, (@[ @"mRemoteNXT.1.log", @"mRemoteNXT.2.log", @"mRemoteNXT.3.log",
                                          @"mRemoteNXT.log", @"mRemoteNXT.prev.log" ]));
    XCTAssertEqualObjects([self read:@"mRemoteNXT.prev.log"], @"kept\n");

    // Oldest to newest, the entries run on from one file to the next without a gap, and the
    // last one written is in the current file.
    NSMutableArray<NSNumber *> *all = [NSMutableArray array];
    for (NSString *name in @[ @"mRemoteNXT.3.log", @"mRemoteNXT.2.log", @"mRemoteNXT.1.log", @"mRemoteNXT.log" ]) {
        NSArray<NSNumber *> *entries = [self entriesIn:name];
        XCTAssertGreaterThan(entries.count, (NSUInteger)0, @"%@", name);
        [all addObjectsFromArray:entries];
    }
    XCTAssertEqualObjects(all.lastObject, @99);
    for (NSUInteger i = 1; i < all.count; i++)
        XCTAssertEqual(all[i].integerValue, all[i - 1].integerValue + 1, @"after entry %@", all[i - 1]);

    // A full file stops at the line that took it over the limit.
    for (NSString *name in @[ @"mRemoteNXT.3.log", @"mRemoteNXT.2.log", @"mRemoteNXT.1.log" ]) {
        unsigned long long size =
            [[NSFileManager.defaultManager attributesOfItemAtPath:[self path:name] error:NULL] fileSize];
        XCTAssertGreaterThanOrEqual(size, 1000ull, @"%@", name);
        XCTAssertLessThan(size, 1500ull, @"%@", name);
    }
}

- (void)testAFullLogFromBeforeIsMovedAsideWhenLoggingStarts {
    NSString *old = [@"" stringByPaddingToLength:5000 withString:@"old\n" startingAtIndex:0];
    [self write:old to:@"mRemoteNXT.log"];
    rdpprobe_set_log_limit(1000);
    rdpcore_set_diagnostic_logging(1, _dir.fileSystemRepresentation);
    rdpprobe_log("entry 0 new");
    rdpcore_set_diagnostic_logging(0, NULL);

    XCTAssertEqualObjects(self.files, (@[ @"mRemoteNXT.1.log", @"mRemoteNXT.log" ]));
    XCTAssertEqualObjects([self read:@"mRemoteNXT.1.log"], old);
    XCTAssertEqualObjects([self entriesIn:@"mRemoteNXT.log"], @[ @0 ]);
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
