// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class RDPServerTrustTests: XCTestCase {
    private typealias Policy = RDPCertificateTrust.Policy
    private let day = Date(timeIntervalSinceReferenceDate: 820_000_000)
    private let key = "srv01.example:3389"

    private func verdict(_ policy: Policy = .ask, certificate: Bool = false,
                         remembered: Bool? = nil) -> RDPServerTrust.Verdict {
        RDPServerTrust.evaluate(policy: policy, certificateRemembered: certificate,
                                remembered: remembered.map { KnownServer(key: key, verified: $0, since: day) })
    }

    // MARK: - When to ask

    func testAsksAboutAnUnknownServer() {
        XCTAssertEqual(verdict(), .askNew)
    }

    func testAcceptedServerIsNotAskedAboutAgain() {
        XCTAssertEqual(verdict(remembered: false), .accept)
        // It was let through after its certificate was gone, with the warning.
        XCTAssertEqual(verdict(certificate: true, remembered: false), .accept)
    }

    func testWarnsWhenTheCertificateIsGone() {
        // One this Mac trusts, one the user trusted, and both.
        XCTAssertEqual(verdict(remembered: true), .askChanged)
        XCTAssertEqual(verdict(certificate: true), .askChanged)
        XCTAssertEqual(verdict(certificate: true, remembered: true), .askChanged)
    }

    /// Refusing never asks, and as with certificates what was accepted before stays accepted.
    func testStrictRefusesWhatWasNotAccepted() {
        XCTAssertEqual(verdict(.strict), .reject)
        XCTAssertEqual(verdict(.strict, remembered: true), .reject)
        XCTAssertEqual(verdict(.strict, certificate: true), .reject)
        XCTAssertEqual(verdict(.strict, remembered: false), .accept)
    }

    func testAcceptAllAsksNothing() {
        for certificate in [true, false] {
            for remembered in [nil, true, false] as [Bool?] {
                XCTAssertEqual(verdict(.acceptAll, certificate: certificate, remembered: remembered), .accept)
            }
        }
    }

    // MARK: - What a certificate leaves behind

    /// Both lists in a defaults suite of their own, removed afterwards: the user's defaults
    /// are never touched.
    private func withStores(_ body: (RDPCertificateTrust.DefaultsStore, KnownServers) throws -> Void) throws {
        let suite = "RDPServerTrustTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(RDPCertificateTrust.DefaultsStore(defaults: defaults), KnownServers(defaults: defaults, key: "rdpKnownServers"))
    }

    private func verdict(_ certificates: RDPCertificateTrust.DefaultsStore, _ servers: KnownServers) -> RDPServerTrust.Verdict {
        RDPServerTrust.evaluate(policy: .ask, certificateRemembered: certificates.fingerprint(for: key) != nil,
                                remembered: servers.server(for: key))
    }

    /// Nothing else would remember a certificate that passes in silence.
    func testAServerWithACertificateThisMacTrustsIsHeldToIt() throws {
        try withStores { certificates, servers in
            for policy in [Policy.ask, .strict] {
                servers.forgetAll()
                RDPServerTrust.keepCertificate(of: key, policy: policy, certificates: certificates, servers: servers)
                XCTAssertEqual(servers.server(for: key)?.verified, true)
                XCTAssertEqual(verdict(certificates, servers), .askChanged)
            }
        }
    }

    /// Under Accept all the certificate was not looked at: it says nothing about the server.
    func testAcceptAllKeepsNothing() throws {
        try withStores { certificates, servers in
            RDPServerTrust.keepCertificate(of: key, policy: .acceptAll, certificates: certificates, servers: servers)
            XCTAssertEqual(servers.count, 0)
        }
    }

    /// The certificates have a list of their own: a server is not in both.
    func testACertificateTheUserTrustedIsKeptOnlyAmongTheCertificates() throws {
        try withStores { certificates, servers in
            servers.remember(key, verified: true, at: day)
            certificates.remember("AB:CD", for: key)
            RDPServerTrust.keepCertificate(of: key, policy: .ask, certificates: certificates, servers: servers)
            XCTAssertEqual(servers.count, 0)
            XCTAssertEqual(verdict(certificates, servers), .askChanged)
        }
    }

    /// Accepted without TLS while it had none, a server that shows a certificate again is
    /// warned about when that one goes too.
    func testACertificateEndsAnEarlierYes() throws {
        try withStores { certificates, servers in
            servers.remember(key, verified: false, at: day)
            XCTAssertEqual(verdict(certificates, servers), .accept)
            RDPServerTrust.keepCertificate(of: key, policy: .ask, certificates: certificates, servers: servers)
            XCTAssertEqual(verdict(certificates, servers), .askChanged)

            servers.remember(key, verified: false, at: day)
            certificates.remember("AB:CD", for: key)
            XCTAssertEqual(verdict(certificates, servers), .accept)
            RDPServerTrust.keepCertificate(of: key, policy: .ask, certificates: certificates, servers: servers)
            XCTAssertEqual(verdict(certificates, servers), .askChanged)
        }
    }

    func testOtherServersAreLeftAlone() throws {
        try withStores { certificates, servers in
            servers.remember("srv02.example:3389", verified: false, at: day)
            certificates.remember("AB:CD", for: key)
            RDPServerTrust.keepCertificate(of: key, policy: .ask, certificates: certificates, servers: servers)
            XCTAssertEqual(servers.entries().map(\.key), ["srv02.example:3389"])
        }
    }
}
