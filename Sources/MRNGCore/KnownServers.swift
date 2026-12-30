// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// What is remembered about a server that was let have the logon of its connection.
public struct KnownServer: Equatable, Sendable {
    /// "host:port", as RDPCertificateTrust.storeKey writes it.
    public let key: String
    /// It proved who it is, with a certificate this Mac trusts. False: it did not, and the
    /// user went on with it all the same.
    public let verified: Bool
    /// When that was, the first time.
    public let since: Date

    public init(key: String, verified: Bool, since: Date) {
        self.key = key
        self.verified = verified
        self.since = since
    }
}

/// The servers remembered, in UserDefaults under one dictionary for each protocol.
public final class KnownServers {
    public static let vnc = KnownServers(key: "vncKnownServers")
    public static let rdp = KnownServers(key: "rdpKnownServers")

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String) {
        self.defaults = defaults
        self.key = key
    }

    private var all: [String: Any] { defaults.dictionary(forKey: key) ?? [:] }

    private func change(_ body: (inout [String: Any]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var servers = all
        body(&servers)
        if servers.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(servers, forKey: key) }
    }

    private static func server(_ key: String, _ value: Any?) -> KnownServer? {
        guard let v = value as? [String: Any], let verified = v["verified"] as? Bool,
              let since = v["since"] as? Date else { return nil }
        return KnownServer(key: key, verified: verified, since: since)
    }

    public func server(for key: String) -> KnownServer? {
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
    public func entries() -> [KnownServer] {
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
    public func replaceAll(with list: [KnownServer]) {
        change { servers in
            servers = [:]
            for s in list { servers[s.key] = ["verified": s.verified, "since": s.since] }
        }
    }
}
