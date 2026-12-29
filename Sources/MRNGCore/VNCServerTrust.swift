// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Deciding whether a VNC server may have the password of its connection.
///
/// Most VNC logons say nothing about who is at the other end. Apple's (Screen Sharing) and
/// UltraVNC's MS-Logon II encrypt the account with numbers the server picks, and VeNCrypt over
/// TLS without a certificate with a key agreed on with whoever answered: in all three, a
/// computer that answers in the server's place reads the account. Only VeNCrypt's X509 logons
/// check a certificate, and LibVNCClient has done that by the time it asks for the password.
///
/// The classic VNC password is different: the server gets an answer worked out from it, not
/// the password itself, so there is no question.
///
/// For the others the user is asked, once for each server: what was answered is kept by its
/// address and port. A server that had a certificate and comes without one is asked about
/// again, with a warning and whatever the logon, because that is how a computer in its place
/// would look.
public enum VNCServerTrust {

    /// What is remembered about a server.
    public struct Server: Equatable, Sendable {
        /// "host:port", as `key` writes it.
        public let key: String
        /// It proved who it is, with a certificate this Mac trusts. False: it did not, and the
        /// user let it have the password all the same.
        public let verified: Bool
        /// When that was, the first time.
        public let since: Date

        public init(key: String, verified: Bool, since: Date) {
            self.key = key
            self.verified = verified
            self.since = since
        }
    }

    public static func key(host: String, port: Int) -> String {
        RDPCertificateTrust.storeKey(host: host, port: port)
    }

    // MARK: - The decision

    public enum Verdict: Equatable, Sendable {
        /// Log on without asking.
        case logOn
        /// Nothing is remembered about this server: ask whether it may have the password.
        case askNew
        /// It proved who it is before, and does not any more: warn before going on.
        case askChanged
    }

    /// - Parameters:
    ///   - verified: the server has shown a certificate this Mac trusts for its address.
    ///   - passwordSent: the logon hands the server the password itself. False for the classic
    ///     VNC one.
    public static func evaluate(verified: Bool, passwordSent: Bool, remembered: Server?) -> Verdict {
        if verified { return .logOn }
        guard let remembered else { return passwordSent ? .askNew : .logOn }
        return remembered.verified ? .askChanged : .logOn
    }

    // MARK: - Remembered servers

    /// The servers remembered, in UserDefaults under one dictionary.
    public final class KnownServers {
        public static let shared = KnownServers()
        private let defaults: UserDefaults
        private let key = "vncKnownServers"
        private let lock = NSLock()

        public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

        private var all: [String: Any] { defaults.dictionary(forKey: key) ?? [:] }

        private func change(_ body: (inout [String: Any]) -> Void) {
            lock.lock(); defer { lock.unlock() }
            var servers = all
            body(&servers)
            if servers.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(servers, forKey: key) }
        }

        private static func server(_ key: String, _ value: Any?) -> Server? {
            guard let v = value as? [String: Any], let verified = v["verified"] as? Bool,
                  let since = v["since"] as? Date else { return nil }
            return Server(key: key, verified: verified, since: since)
        }

        public func server(for key: String) -> Server? {
            lock.lock(); defer { lock.unlock() }
            return Self.server(key, all[key])
        }

        /// Keeps that the server proved who it is, or that it was accepted without doing so.
        /// The later of the two is the one that counts; the same again changes nothing.
        public func remember(_ key: String, verified: Bool, at date: Date = Date()) {
            guard server(for: key)?.verified != verified else { return }
            change { $0[key] = ["verified": verified, "since": date] }
        }

        /// Every remembered server, sorted the way Finder sorts names.
        public func entries() -> [Server] {
            lock.lock(); defer { lock.unlock() }
            return all.compactMap { Self.server($0.key, $0.value) }
                .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        }

        public var count: Int { entries().count }

        /// Forgets these servers: each is asked about again at its next connection.
        public func forget(_ keys: Set<String>) {
            change { servers in keys.forEach { servers[$0] = nil } }
        }

        public func forgetAll() { change { $0 = [:] } }

        /// Puts `list` in place of every remembered server: the settings file's list, when one
        /// is imported.
        public func replaceAll(with list: [Server]) {
            change { servers in
                servers = [:]
                for s in list { servers[s.key] = ["verified": s.verified, "since": s.since] }
            }
        }
    }
}
