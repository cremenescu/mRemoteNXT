/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// Every reason the engines can name ("VNC.Reason.*", "RDP.Reason.*") has its text in each
// of the app's languages: a key without an entry would show the user the key itself.

#import <XCTest/XCTest.h>

@interface ReasonKeyTests : XCTestCase
@end

@implementation ReasonKeyTests

/// The repository, found from this file's own path (Tests/EngineTests/ReasonKeyTests.m).
static NSURL *repository(void) {
    return [[[[NSURL fileURLWithPath:@(__FILE__)] URLByDeletingLastPathComponent]
        URLByDeletingLastPathComponent] URLByDeletingLastPathComponent];
}

- (void)testEveryReasonHasItsTextInEveryLanguage {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *root = repository();
    NSRegularExpression *literal =
        [NSRegularExpression regularExpressionWithPattern:@"\"((?:VNC|RDP)\\.Reason\\.[A-Za-z0-9]+)\""
                                                  options:0
                                                    error:NULL];
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (NSString *dir in @[ @"App/VNC", @"App/RDP" ]) {
        NSURL *folder = [root URLByAppendingPathComponent:dir];
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:folder.path error:NULL];
        XCTAssertGreaterThan(names.count, 0u, @"%@ not found", folder.path);
        for (NSString *name in names) {
            if (![@[ @"c", @"h", @"m" ] containsObject:name.pathExtension]) continue;
            NSString *text = [NSString stringWithContentsOfURL:[folder URLByAppendingPathComponent:name]
                                                      encoding:NSUTF8StringEncoding
                                                         error:NULL];
            for (NSTextCheckingResult *m in [literal matchesInString:text options:0 range:NSMakeRange(0, text.length)])
                [keys addObject:[text substringWithRange:[m rangeAtIndex:1]]];
        }
    }
    XCTAssertGreaterThan([keys filteredSetUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'VNC.'"]].count, 5u);
    XCTAssertGreaterThan([keys filteredSetUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'RDP.'"]].count, 5u);

    NSURL *resources = [root URLByAppendingPathComponent:@"App/Resources"];
    NSArray<NSString *> *languages = [[fm contentsOfDirectoryAtPath:resources.path error:NULL]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF ENDSWITH '.lproj'"]];
    XCTAssertGreaterThanOrEqual(languages.count, 6u);
    for (NSString *language in languages) {
        NSURL *strings = [[resources URLByAppendingPathComponent:language] URLByAppendingPathComponent:@"Localizable.strings"];
        NSDictionary<NSString *, NSString *> *table = [NSDictionary dictionaryWithContentsOfURL:strings];
        XCTAssertNotNil(table, @"%@ does not parse", strings.path);
        for (NSString *key in [keys.allObjects sortedArrayUsingSelector:@selector(compare:)])
            XCTAssertGreaterThan(table[key].length, 0u, @"%@ has no text for %@", language, key);
    }
}

@end
