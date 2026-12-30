// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class VNCServerTrustTests: XCTestCase {
    private let day = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func verdict(verified: Bool = false, passwordSent: Bool,
                         remembered: Bool? = nil) -> VNCServerTrust.Verdict {
        VNCServerTrust.evaluate(verified: verified, passwordSent: passwordSent,
                                remembered: remembered.map { KnownServer(key: "k", verified: $0, since: day) })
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
}
