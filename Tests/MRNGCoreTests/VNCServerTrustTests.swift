// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class VNCServerTrustTests: XCTestCase {
    private typealias Server = VNCServerTrust.Server
    private let day = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func verdict(verified: Bool = false, passwordSent: Bool,
                         remembered: Bool? = nil) -> VNCServerTrust.Verdict {
        VNCServerTrust.evaluate(verified: verified, passwordSent: passwordSent,
                                remembered: remembered.map { Server(key: "k", verified: $0, since: day) })
    }

    // MARK: - When to ask

    func testAsksBeforeThePasswordGoesToAnUnknownServer() {
        XCTAssertEqual(verdict(passwordSent: true), .askNew)
    }

    /// The classic VNC logon, which never sends the password, asks nothing.
    func testAsksNothingWhenOnlyAnAnswerGoesOut() {
        XCTAssertEqual(verdict(passwordSent: false), .logOn)
    }

    func testAcceptedServerIsNotAskedAboutAgain() {
        XCTAssertEqual(verdict(passwordSent: true, remembered: false), .logOn)
        XCTAssertEqual(verdict(passwordSent: false, remembered: false), .logOn)
    }

    func testVerifiedServerIsNeverAskedAbout() {
        for passwordSent in [true, false] {
            for remembered in [nil, true, false] as [Bool?] {
                XCTAssertEqual(verdict(verified: true, passwordSent: passwordSent, remembered: remembered), .logOn)
            }
        }
    }

    /// Whatever the logon: the answer to a classic challenge would also go to a computer that
    /// is not the one with the certificate.
    func testWarnsWhenTheCertificateIsGone() {
        XCTAssertEqual(verdict(passwordSent: true, remembered: true), .askChanged)
        XCTAssertEqual(verdict(passwordSent: false, remembered: true), .askChanged)
    }

    func testKeyIsPerHostAndPort() {
        XCTAssertEqual(VNCServerTrust.key(host: "Mac-Mini.local", port: 5900), "mac-mini.local:5900")
        XCTAssertNotEqual(VNCServerTrust.key(host: "mac-mini.local", port: 5901),
                          VNCServerTrust.key(host: "mac-mini.local", port: 5900))
    }

    // MARK: - What is remembered

    /// A store in a defaults suite of its own, removed afterwards: the user's defaults are
    /// never touched.
    private func withServers(_ body: (VNCServerTrust.KnownServers, UserDefaults) throws -> Void) throws {
        let suite = "VNCServerTrustTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(VNCServerTrust.KnownServers(defaults: defaults), defaults)
    }

    func testRemembersTheAnswer() throws {
        try withServers { servers, defaults in
            XCTAssertNil(servers.server(for: "mac.example:5900"))
            servers.remember("mac.example:5900", verified: false, at: day)
            XCTAssertEqual(servers.server(for: "mac.example:5900"),
                           Server(key: "mac.example:5900", verified: false, since: day))
            XCTAssertNil(servers.server(for: "mac.example:5901"))
            // Read back by another store, as after a restart.
            XCTAssertEqual(VNCServerTrust.KnownServers(defaults: defaults).entries(), servers.entries())
        }
    }

    /// A server is remembered at every connection: the date stays that of the first.
    func testTheSameAgainKeepsTheFirstDate() throws {
        try withServers { servers, _ in
            for verified in [false, true] {
                servers.remember("a.example:5900", verified: verified, at: day)
                servers.remember("a.example:5900", verified: verified, at: day + 86_400)
                XCTAssertEqual(servers.server(for: "a.example:5900"),
                               Server(key: "a.example:5900", verified: verified, since: day))
            }
        }
    }

    /// An accepted server that gets a certificate is held to it from then on, and one that was
    /// let through without its certificate is not asked about at every connection.
    func testTheLaterOfTheTwoCounts() throws {
        try withServers { servers, _ in
            servers.remember("a.example:5900", verified: false, at: day)
            servers.remember("a.example:5900", verified: true, at: day + 1)
            XCTAssertEqual(VNCServerTrust.evaluate(verified: false, passwordSent: true,
                                                   remembered: servers.server(for: "a.example:5900")), .askChanged)
            servers.remember("a.example:5900", verified: false, at: day + 2)
            XCTAssertEqual(VNCServerTrust.evaluate(verified: false, passwordSent: true,
                                                   remembered: servers.server(for: "a.example:5900")), .logOn)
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
            XCTAssertNil(defaults.object(forKey: "vncKnownServers"))
        }
    }

    func testForgetAllLeavesNothing() throws {
        try withServers { servers, defaults in
            servers.remember("a.example:5900", verified: true, at: day)
            servers.forgetAll()
            XCTAssertEqual(servers.count, 0)
            XCTAssertNil(defaults.object(forKey: "vncKnownServers"))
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
            let list = [Server(key: "a.example:5900", verified: true, since: day),
                        Server(key: "b.example:5900", verified: false, since: day + 5)]
            servers.replaceAll(with: list)
            XCTAssertEqual(servers.entries(), list)
            servers.replaceAll(with: [])
            XCTAssertNil(defaults.object(forKey: "vncKnownServers"))
        }
    }

    /// Something else written under a server is as if nothing were: it is asked about.
    func testAnEntryThatCannotBeReadIsNotRemembered() throws {
        try withServers { servers, defaults in
            defaults.set(["a.example:5900": true, "b.example:5900": ["verified": false],
                          "c.example:5900": ["verified": false, "since": day]], forKey: "vncKnownServers")
            XCTAssertNil(servers.server(for: "a.example:5900"))
            XCTAssertNil(servers.server(for: "b.example:5900"))
            XCTAssertEqual(servers.entries().map(\.key), ["c.example:5900"])
            XCTAssertEqual(servers.count, 1)
        }
    }
}
