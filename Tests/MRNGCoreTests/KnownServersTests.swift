// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class KnownServersTests: XCTestCase {
    private static let key = "knownServers"
    private let day = Date(timeIntervalSinceReferenceDate: 820_000_000)

    /// A store in a defaults suite of its own, removed afterwards: the user's defaults are
    /// never touched.
    private func withServers(_ body: (KnownServers, UserDefaults) throws -> Void) throws {
        let suite = "KnownServersTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(KnownServers(defaults: defaults, key: Self.key), defaults)
    }

    func testRemembersTheAnswer() throws {
        try withServers { servers, defaults in
            XCTAssertNil(servers.server(for: "mac.example:5900"))
            servers.remember("mac.example:5900", verified: false, at: day)
            XCTAssertEqual(servers.server(for: "mac.example:5900"),
                           KnownServer(key: "mac.example:5900", verified: false, since: day))
            XCTAssertNil(servers.server(for: "mac.example:5901"))
            // Read back by another store, as after a restart.
            XCTAssertEqual(KnownServers(defaults: defaults, key: Self.key).entries(), servers.entries())
        }
    }

    /// A server is remembered at every connection: the date stays that of the first.
    func testTheSameAgainKeepsTheFirstDate() throws {
        try withServers { servers, _ in
            for verified in [false, true] {
                servers.remember("a.example:5900", verified: verified, at: day)
                servers.remember("a.example:5900", verified: verified, at: day + 86_400)
                XCTAssertEqual(servers.server(for: "a.example:5900"),
                               KnownServer(key: "a.example:5900", verified: verified, since: day))
            }
        }
    }

    /// An accepted server that gets a certificate is held to it from then on, and one that was
    /// let through without its certificate is not asked about at every connection.
    func testTheLaterOfTheTwoCounts() throws {
        try withServers { servers, _ in
            for (n, verified) in [false, true, false].enumerated() {
                servers.remember("a.example:5900", verified: verified, at: day + Double(n))
                XCTAssertEqual(servers.server(for: "a.example:5900"),
                               KnownServer(key: "a.example:5900", verified: verified, since: day + Double(n)))
            }
            XCTAssertEqual(servers.count, 1)
        }
    }

    /// Each protocol has a list of its own, told apart by the key.
    func testAListKnowsNothingOfAnother() throws {
        try withServers { servers, defaults in
            servers.remember("a.example:5900", verified: false, at: day)
            let other = KnownServers(defaults: defaults, key: Self.key + "Other")
            XCTAssertNil(other.server(for: "a.example:5900"))
            other.forgetAll()
            XCTAssertEqual(servers.count, 1)
        }
    }

    func testForgetsOnlyTheChosenServers() throws {
        try withServers { servers, defaults in
            for server in ["a.example:5900", "b.example:5900", "c.example:5900"] {
                servers.remember(server, verified: false, at: day)
            }
            servers.forget(["a.example:5900", "c.example:5900"])
            XCTAssertEqual(servers.entries().map(\.key), ["b.example:5900"])
            XCTAssertNil(servers.server(for: "a.example:5900"))
            // The last one leaves nothing behind.
            servers.forget(["b.example:5900"])
            XCTAssertNil(defaults.object(forKey: Self.key))
        }
    }

    func testForgetAllLeavesNothing() throws {
        try withServers { servers, defaults in
            servers.remember("a.example:5900", verified: true, at: day)
            servers.forgetAll()
            XCTAssertEqual(servers.count, 0)
            XCTAssertNil(defaults.object(forKey: Self.key))
        }
    }

    func testListIsSortedLikeFinder() throws {
        try withServers { servers, _ in
            for server in ["vm10.example:5900", "vm9.example:5901", "10.0.0.5:5900", "vm9.example:5900"] {
                servers.remember(server, verified: false, at: day)
            }
            XCTAssertEqual(servers.entries().map(\.key),
                           ["10.0.0.5:5900", "vm9.example:5900", "vm9.example:5901", "vm10.example:5900"])
        }
    }

    /// What an imported settings file does: its list in place of the one remembered here.
    func testReplaceAllPutsTheListInPlace() throws {
        try withServers { servers, defaults in
            servers.remember("old.example:5900", verified: true, at: day)
            let list = [KnownServer(key: "a.example:5900", verified: true, since: day),
                        KnownServer(key: "b.example:5900", verified: false, since: day + 5)]
            servers.replaceAll(with: list)
            XCTAssertEqual(servers.entries(), list)
            servers.replaceAll(with: [])
            XCTAssertNil(defaults.object(forKey: Self.key))
        }
    }

    /// Something else written under a server is as if nothing were: it is asked about.
    func testAnEntryThatCannotBeReadIsNotRemembered() throws {
        try withServers { servers, defaults in
            defaults.set(["a.example:5900": true, "b.example:5900": ["verified": false],
                          "c.example:5900": ["verified": false, "since": day]], forKey: Self.key)
            XCTAssertNil(servers.server(for: "a.example:5900"))
            XCTAssertNil(servers.server(for: "b.example:5900"))
            XCTAssertEqual(servers.entries().map(\.key), ["c.example:5900"])
            XCTAssertEqual(servers.count, 1)
        }
    }
}
