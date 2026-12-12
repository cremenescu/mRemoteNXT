// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import CryptoKit
import Security

/// Deciding whether to trust the TLS certificate an RDP server (or its RD Gateway)
/// presents.
///
/// FreeRDP hands the whole chain over (ExternalCertificateManagement) and does no checking
/// of its own, so everything happens here, in this order:
///
/// 1. The chain is evaluated by macOS against the system's trust settings, with the
///    host name the connection was made to. A certificate issued by a CA this Mac trusts
///    (a public one, or an enterprise CA pushed by MDM) and naming the host passes silently.
/// 2. Otherwise the leaf's SHA-256 fingerprint is compared with the one remembered for
///    this host and port. The same certificate as last time passes silently.
/// 3. Otherwise it is new (nothing remembered) or changed (something else remembered),
///    and the policy decides: ask the user, refuse, or — only when explicitly chosen —
///    accept it unseen like versions before this check existed.
///
/// Self-signed RDP certificates on hosts reached by IP are the normal case on a LAN; step 2
/// is what keeps them from prompting every time while still noticing when one is swapped.
public enum RDPCertificateTrust {

    // MARK: - Policy

    /// What to do with a certificate the system does not trust.
    public enum Policy: String, CaseIterable, Sendable {
        /// Ask on first use, warn when it changes (default).
        case ask
        /// Refuse anything the system does not trust and that was not accepted before.
        case strict
        /// Accept every certificate unseen. The behaviour of every version up to 0.10.0;
        /// it lets anyone between this Mac and the server read the logon.
        case acceptAll
    }

    /// The policy for one connection: the app-wide setting, tightened by the connection's
    /// own mRemoteNG attribute `RDPAuthenticationLevel`.
    ///
    /// `AuthRequired` ("Don't connect if authentication fails") never accepts a certificate
    /// unseen: under the app-wide `acceptAll` it asks instead. It does not make it strict,
    /// because a strict policy never asks and so could never remember the self-signed
    /// certificate of a LAN host; such a connection would never connect again.
    /// `NoAuth` ("Always connect, even if authentication fails") is mRemoteNG's default and
    /// so sits on almost every connection in every file; honouring it would switch the
    /// check off for nearly everyone without anybody having chosen that. It is therefore
    /// read like `WarnOnFailedAuth`. Turning the check off is the app-wide `acceptAll`.
    public static func effectivePolicy(appPolicy: Policy, authenticationLevel: String) -> Policy {
        if authenticationLevel == "AuthRequired" && appPolicy == .acceptAll { return .ask }
        return appPolicy
    }

    // MARK: - What the server presented

    /// The certificate details worth showing someone who has to decide.
    public struct CertificateInfo: Equatable, Sendable {
        public let subject: String
        public let issuer: String
        /// SHA-256 over the leaf's DER, upper-case hex pairs joined by colons.
        public let fingerprint: String
        public let notBefore: Date?
        public let notAfter: Date?
        public let selfSigned: Bool
    }

    /// Splits a PEM bundle into DER blobs, leaf first (the order FreeRDP sends them in).
    public static func derCertificates(fromPEM pem: String) -> [Data] {
        var result: [Data] = []
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        var rest = Substring(pem)
        while let b = rest.range(of: begin) {
            guard let e = rest.range(of: end, range: b.upperBound..<rest.endIndex) else { break }
            let body = rest[b.upperBound..<e.lowerBound].filter { !$0.isWhitespace }
            if let der = Data(base64Encoded: String(body)) { result.append(der) }
            rest = rest[e.upperBound...]
        }
        return result
    }

    public static func fingerprint(ofDER der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    public static func info(forDER der: Data) -> CertificateInfo? {
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        let subject = (SecCertificateCopySubjectSummary(cert) as String?) ?? ""
        var issuer = ""
        var notBefore: Date?
        var notAfter: Date?
        let keys = [kSecOIDX509V1IssuerName, kSecOIDX509V1ValidityNotBefore,
                    kSecOIDX509V1ValidityNotAfter] as CFArray
        if let values = SecCertificateCopyValues(cert, keys, nil) as? [CFString: Any] {
            issuer = Self.commonName(in: values[kSecOIDX509V1IssuerName]) ?? ""
            notBefore = Self.date(in: values[kSecOIDX509V1ValidityNotBefore])
            notAfter = Self.date(in: values[kSecOIDX509V1ValidityNotAfter])
        }
        let subjectDN = SecCertificateCopyNormalizedSubjectSequence(cert) as Data?
        let issuerDN = SecCertificateCopyNormalizedIssuerSequence(cert) as Data?
        return CertificateInfo(subject: subject,
                               issuer: issuer.isEmpty ? subject : issuer,
                               fingerprint: fingerprint(ofDER: der),
                               notBefore: notBefore, notAfter: notAfter,
                               selfSigned: subjectDN != nil && subjectDN == issuerDN)
    }

    private static func commonName(in property: Any?) -> String? {
        guard let dict = property as? [CFString: Any],
              let entries = dict[kSecPropertyKeyValue] as? [[CFString: Any]] else { return nil }
        let cn = kSecOIDCommonName as String
        for entry in entries where (entry[kSecPropertyKeyLabel] as? String) == cn {
            if let v = entry[kSecPropertyKeyValue] as? String { return v }
        }
        return nil
    }

    private static func date(in property: Any?) -> Date? {
        guard let dict = property as? [CFString: Any],
              let n = dict[kSecPropertyKeyValue] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: n.doubleValue)
    }

    /// Whether macOS trusts the chain for a TLS server called `host` (a name or an IP).
    public static func systemTrusts(chain: [Data], host: String) -> Bool {
        let certs = chain.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !certs.isEmpty, certs.count == chain.count else { return false }
        let policy = SecPolicyCreateSSL(true, host as CFString)
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certs as CFArray, policy, &trust) == errSecSuccess,
              let trust else { return false }
        var error: CFError?
        return SecTrustEvaluateWithError(trust, &error)
    }

    // MARK: - Remembered certificates

    /// Where accepted fingerprints are kept, by "host:port". A protocol so tests can use
    /// a dictionary instead of the user's defaults.
    public protocol Store: AnyObject {
        func fingerprint(for key: String) -> String?
        func remember(_ fingerprint: String, for key: String)
        func forgetAll()
        var count: Int { get }
    }

    public static func storeKey(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    /// A remembered certificate, as Settings lists it.
    public struct RememberedCertificate: Equatable, Sendable {
        /// "host:port", as storeKey writes it.
        public let key: String
        public let fingerprint: String
        /// What the certificate said when it was trusted. Nil for one trusted before these
        /// were kept.
        public let details: Details?

        public init(key: String, fingerprint: String, details: Details?) {
            self.key = key
            self.fingerprint = fingerprint
            self.details = details
        }

        public struct Details: Equatable, Sendable {
            /// Who the certificate was issued to.
            public let subject: String
            public let notAfter: Date?
            /// When it was trusted.
            public let trusted: Date

            public init(subject: String, notAfter: Date?, trusted: Date) {
                self.subject = subject
                self.notAfter = notAfter
                self.trusted = trusted
            }
        }
    }

    /// Fingerprints in UserDefaults under one dictionary, which is all the decision reads.
    /// What Settings shows about each certificate sits in a second dictionary beside it.
    public final class DefaultsStore: Store {
        public static let shared = DefaultsStore()
        private let defaults: UserDefaults
        private let key = "rdpTrustedCertificates"
        /// Came after the fingerprints, so a fingerprint may have no entry here. Each entry
        /// names the fingerprint it describes and counts only while that one is trusted.
        private let detailsKey = "rdpTrustedCertificateDetails"
        private let lock = NSLock()

        public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

        private var all: [String: String] {
            defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        }
        private var allDetails: [String: Any] {
            defaults.dictionary(forKey: detailsKey) ?? [:]
        }
        public func fingerprint(for key: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            return all[key]
        }
        /// Trusts a fingerprint alone: Settings lists it without details.
        public func remember(_ fingerprint: String, for k: String) {
            lock.lock(); defer { lock.unlock() }
            write(fingerprint, details: nil, for: k)
        }
        /// Trusts the certificate and keeps who it was issued to and until when, for Settings.
        public func remember(_ certificate: CertificateInfo, for k: String, at date: Date = Date()) {
            lock.lock(); defer { lock.unlock() }
            var details: [String: Any] = ["fingerprint": certificate.fingerprint,
                                          "subject": certificate.subject,
                                          "trusted": date]
            if let notAfter = certificate.notAfter { details["notAfter"] = notAfter }
            write(certificate.fingerprint, details: details, for: k)
        }
        private func write(_ fingerprint: String, details: [String: Any]?, for k: String) {
            var d = all
            d[k] = fingerprint
            defaults.set(d, forKey: key)
            var x = allDetails
            x[k] = details
            store(x, under: detailsKey)
        }
        /// Every remembered certificate, sorted by server the way Finder sorts names.
        public func entries() -> [RememberedCertificate] {
            lock.lock(); defer { lock.unlock() }
            let details = allDetails
            return all.map { k, fingerprint in
                RememberedCertificate(key: k, fingerprint: fingerprint,
                                      details: Self.details(details[k], of: fingerprint))
            }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        }
        /// Forgets the certificates of these servers: each asks again at its next connection.
        public func forget(_ keys: Set<String>) {
            lock.lock(); defer { lock.unlock() }
            store(all.filter { !keys.contains($0.key) }, under: key)
            store(allDetails.filter { !keys.contains($0.key) }, under: detailsKey)
        }
        public func forgetAll() {
            lock.lock(); defer { lock.unlock() }
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: detailsKey)
        }
        /// Puts `list` in place of every remembered certificate: the settings file's list,
        /// when one is imported. Details are kept as `remember` keeps them, under the
        /// fingerprint they describe.
        public func replaceAll(with list: [RememberedCertificate]) {
            lock.lock(); defer { lock.unlock() }
            var fingerprints: [String: String] = [:]
            var details: [String: Any] = [:]
            for c in list {
                fingerprints[c.key] = c.fingerprint
                guard let d = c.details else { continue }
                var x: [String: Any] = ["fingerprint": c.fingerprint, "subject": d.subject, "trusted": d.trusted]
                if let notAfter = d.notAfter { x["notAfter"] = notAfter }
                details[c.key] = x
            }
            store(fingerprints, under: key)
            store(details, under: detailsKey)
        }
        public var count: Int {
            lock.lock(); defer { lock.unlock() }
            return all.count
        }

        private func store(_ dictionary: [String: Any], under k: String) {
            if dictionary.isEmpty { defaults.removeObject(forKey: k) } else { defaults.set(dictionary, forKey: k) }
        }

        /// The details kept for a fingerprint. Those written for another certificate (one
        /// trusted since by a version that kept no details) do not describe this one.
        private static func details(_ value: Any?, of fingerprint: String) -> RememberedCertificate.Details? {
            guard let d = value as? [String: Any], d["fingerprint"] as? String == fingerprint,
                  let subject = d["subject"] as? String, let trusted = d["trusted"] as? Date
            else { return nil }
            return .init(subject: subject, notAfter: d["notAfter"] as? Date, trusted: trusted)
        }
    }

    // MARK: - The decision

    public enum Verdict: Equatable, Sendable {
        /// Connect without asking.
        case accept
        /// Refuse without asking (strict policy, or a chain that could not be read).
        case reject
        /// Nothing is remembered for this host: ask whether to trust it.
        case askNew(CertificateInfo)
        /// A different certificate is remembered for this host: warn before going on.
        case askChanged(CertificateInfo, previousFingerprint: String)
    }

    /// - Parameters:
    ///   - pem: the chain as FreeRDP sent it, leaf first.
    ///   - systemTrust: injectable for tests; defaults to the system evaluation.
    public static func evaluate(pem: String, host: String, port: Int, policy: Policy,
                                store: Store,
                                systemTrust: ([Data], String) -> Bool = systemTrusts)
        -> Verdict {
        if policy == .acceptAll { return .accept }
        let chain = derCertificates(fromPEM: pem)
        guard let leaf = chain.first else { return .reject }
        // Security.framework is stricter than OpenSSL and refuses some old certificates
        // FreeRDP reads fine. Such a leaf can still be pinned by its fingerprint.
        let info = info(forDER: leaf)
            ?? CertificateInfo(subject: "?", issuer: "?", fingerprint: fingerprint(ofDER: leaf),
                               notBefore: nil, notAfter: nil, selfSigned: false)
        if systemTrust(chain, host) { return .accept }
        let previous = store.fingerprint(for: storeKey(host: host, port: port))
        if previous == info.fingerprint { return .accept }
        if policy == .strict { return .reject }
        if let previous { return .askChanged(info, previousFingerprint: previous) }
        return .askNew(info)
    }
}
