// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class RDPCertificateTrustTests: XCTestCase {
    // Two throwaway self-signed certificates (P-256, CN=rdp-test-a/b.example, valid to
    // 2126). Generated for these tests only; the private keys were not kept.
    private let certA = """
-----BEGIN CERTIFICATE-----
MIIBbzCCARagAwIBAgIUL4BsEQKCBsfOEtBh6+FUyTvjZbAwCgYIKoZIzj0EAwIw
HTEbMBkGA1UEAwwScmRwLXRlc3QtYS5leGFtcGxlMCAXDTI2MTIwNDIwMzYxNVoY
DzIxMjYxMTEwMjAzNjE1WjAdMRswGQYDVQQDDBJyZHAtdGVzdC1hLmV4YW1wbGUw
WTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAQf1K0CnUo+OsuYGD4lF+pZSZzPphD4
9Uhzrr5Idfiig1Mxuj26uIB663gzw3fY+IIUHtDM4BG/u/p4tLtrPGdnozIwMDAd
BgNVHQ4EFgQUg8jA4AccGCR+tdIfekZkcdIk4e0wDwYDVR0TAQH/BAUwAwEB/zAK
BggqhkjOPQQDAgNHADBEAiBZ0pYf5ZPYI/gFJuE0mxPt6/lEt6++cdTiiMaupd2r
AwIgdorVhtfhrAHUdJfXTDQSUuSk9D55datjKunLz0NMZAE=
-----END CERTIFICATE-----
"""
    private let certB = """
-----BEGIN CERTIFICATE-----
MIIBbzCCARagAwIBAgIUCw0IQKx1QcuFyYDb2AedSAMQNbswCgYIKoZIzj0EAwIw
HTEbMBkGA1UEAwwScmRwLXRlc3QtYi5leGFtcGxlMCAXDTI2MTIwNDIwMzYxNVoY
DzIxMjYxMTEwMjAzNjE1WjAdMRswGQYDVQQDDBJyZHAtdGVzdC1iLmV4YW1wbGUw
WTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATe7wr6wuHSITMCEOvTG18FVKdi8wxV
BylnE9tH3HZn2YizqO0n994OP2chEzCCt0TcAKcacbA2KR8g3y1HMiJvozIwMDAd
BgNVHQ4EFgQUaGwEEhMsThW+N13pHYUKD2wNhkcwDwYDVR0TAQH/BAUwAwEB/zAK
BggqhkjOPQQDAgNHADBEAiAVVUWYpbUwfLb+JEMr9Ca3dIlTDCUEdN6lnVnEzNOI
5wIgN469LfJi+f5PWmYw2wQAXuylGYTD+WQy2OE1inshuyM=
-----END CERTIFICATE-----
"""
    private let fingerprintA = "90:07:83:FA:E2:A4:02:96:6B:E4:7B:C6:A1:05:62:BC:DA:89:7D:F9:6B:F1:68:03:9C:B1:E0:2F:0F:00:C1:1E"

    private final class MemoryStore: RDPCertificateTrust.Store {
        var entries: [String: String] = [:]
        func fingerprint(for key: String) -> String? { entries[key] }
        func remember(_ fingerprint: String, for key: String) { entries[key] = fingerprint }
        func forgetAll() { entries.removeAll() }
        var count: Int { entries.count }
    }

    private let untrusted: ([Data], String) -> Bool = { _, _ in false }
    private let trusted: ([Data], String) -> Bool = { _, _ in true }

    private func evaluate(_ pem: String, policy: RDPCertificateTrust.Policy = .ask,
                          store: MemoryStore = MemoryStore(),
                          system: (([Data], String) -> Bool)? = nil) -> RDPCertificateTrust.Verdict {
        RDPCertificateTrust.evaluate(pem: pem, host: "10.0.0.5", port: 3389, policy: policy,
                                     store: store, systemTrust: system ?? untrusted)
    }

    func testParsesPEMChainLeafFirst() {
        let chain = RDPCertificateTrust.derCertificates(fromPEM: certA + "\n" + certB)
        XCTAssertEqual(chain.count, 2)
        XCTAssertEqual(RDPCertificateTrust.fingerprint(ofDER: chain[0]), fingerprintA)
    }

    func testFingerprintMatchesOpenSSL() {
        let der = RDPCertificateTrust.derCertificates(fromPEM: certA)[0]
        XCTAssertEqual(RDPCertificateTrust.fingerprint(ofDER: der), fingerprintA)
    }

    func testInfoOfSelfSignedCertificate() throws {
        let der = RDPCertificateTrust.derCertificates(fromPEM: certA)[0]
        let info = try XCTUnwrap(RDPCertificateTrust.info(forDER: der))
        XCTAssertEqual(info.subject, "rdp-test-a.example")
        XCTAssertEqual(info.issuer, "rdp-test-a.example")
        XCTAssertTrue(info.selfSigned)
        XCTAssertNotNil(info.notAfter)
    }

    func testSystemDoesNotTrustSelfSigned() {
        let chain = RDPCertificateTrust.derCertificates(fromPEM: certA)
        XCTAssertFalse(RDPCertificateTrust.systemTrusts(chain: chain, host: "rdp-test-a.example"))
    }

    func testUnknownCertificateAsks() {
        guard case .askNew(let info) = evaluate(certA) else { return XCTFail("expected askNew") }
        XCTAssertEqual(info.fingerprint, fingerprintA)
    }

    func testRememberedCertificateConnects() {
        let store = MemoryStore()
        store.remember(fingerprintA, for: RDPCertificateTrust.storeKey(host: "10.0.0.5", port: 3389))
        XCTAssertEqual(evaluate(certA, store: store), .accept)
        XCTAssertEqual(evaluate(certA, policy: .strict, store: store), .accept)
    }

    func testChangedCertificateWarns() {
        let store = MemoryStore()
        store.remember(fingerprintA, for: RDPCertificateTrust.storeKey(host: "10.0.0.5", port: 3389))
        guard case .askChanged(_, let previous) = evaluate(certB, store: store) else {
            return XCTFail("expected askChanged")
        }
        XCTAssertEqual(previous, fingerprintA)
    }

    func testStoreKeyIsPerHostAndPort() {
        let store = MemoryStore()
        store.remember(fingerprintA, for: RDPCertificateTrust.storeKey(host: "10.0.0.5", port: 3390))
        guard case .askNew = evaluate(certA, store: store) else { return XCTFail("other port must not match") }
        XCTAssertEqual(RDPCertificateTrust.storeKey(host: "Server.Example", port: 3389), "server.example:3389")
    }

    func testStrictRefusesUnknownAndChanged() {
        XCTAssertEqual(evaluate(certA, policy: .strict), .reject)
        let store = MemoryStore()
        store.remember(fingerprintA, for: RDPCertificateTrust.storeKey(host: "10.0.0.5", port: 3389))
        XCTAssertEqual(evaluate(certB, policy: .strict, store: store), .reject)
    }

    func testSystemTrustedConnectsWithoutAsking() {
        XCTAssertEqual(evaluate(certA, policy: .strict, system: trusted), .accept)
    }

    func testAcceptAllConnectsEvenWhenChanged() {
        let store = MemoryStore()
        store.remember(fingerprintA, for: RDPCertificateTrust.storeKey(host: "10.0.0.5", port: 3389))
        XCTAssertEqual(evaluate(certB, policy: .acceptAll, store: store), .accept)
    }

    func testGarbageIsRefusedUnlessAcceptAll() {
        XCTAssertEqual(evaluate("not a certificate", policy: .ask), .reject)
        XCTAssertEqual(evaluate("", policy: .strict), .reject)
        // Accept all means exactly that, even for something that cannot be read.
        XCTAssertEqual(evaluate("not a certificate", policy: .acceptAll), .accept)
    }

    func testUnparseableLeafIsStillAskedAboutByFingerprint() {
        let der = Data("not DER at all".utf8)
        let pem = "-----BEGIN CERTIFICATE-----\n\(der.base64EncodedString())\n-----END CERTIFICATE-----\n"
        guard case .askNew(let info) = evaluate(pem) else { return XCTFail("expected a prompt") }
        XCTAssertEqual(info.fingerprint, RDPCertificateTrust.fingerprint(ofDER: der))
    }

    func testEffectivePolicy() {
        typealias T = RDPCertificateTrust
        // AuthRequired never accepts unseen, but still lets a self-signed certificate be trusted.
        XCTAssertEqual(T.effectivePolicy(appPolicy: .ask, authenticationLevel: "AuthRequired"), .ask)
        XCTAssertEqual(T.effectivePolicy(appPolicy: .acceptAll, authenticationLevel: "AuthRequired"), .ask)
        XCTAssertEqual(T.effectivePolicy(appPolicy: .strict, authenticationLevel: "AuthRequired"), .strict)
        // NoAuth is mRemoteNG's default on nearly every connection: it must not switch the check off.
        XCTAssertEqual(T.effectivePolicy(appPolicy: .ask, authenticationLevel: "NoAuth"), .ask)
        XCTAssertEqual(T.effectivePolicy(appPolicy: .strict, authenticationLevel: "WarnOnFailedAuth"), .strict)
    }

    func testNodeReadsAuthenticationLevelWithDefault() {
        let node = MRNGNode.makeConnection(name: "rdp", protocolType: "RDP", hostname: "h")
        XCTAssertEqual(node.rdpAuthenticationLevel, "NoAuth")
        node.setAttribute("RDPAuthenticationLevel", "AuthRequired")
        XCTAssertEqual(node.rdpAuthenticationLevel, "AuthRequired")
    }
}
