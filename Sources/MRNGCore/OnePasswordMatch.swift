// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Finds the 1Password items whose websites name a host, for a connection that has no item
/// of its own (Quick Connect). Only `op item list` is read, so nothing secret is involved.
public enum OnePasswordMatch {
    /// The host and port a website names. A website may be typed with or without a scheme
    /// (`rdp://dc-01:3389`, `https://web`, `10.0.0.5`); nil when no host can be read from it.
    public static func hostAndPort(of url: String) -> (host: String, port: Int?)? {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let withScheme = text.contains("://") ? text : "x://" + text
        guard let parts = URLComponents(string: withScheme),
              let host = parts.host, !host.isEmpty else { return nil }
        return (normalized(host), parts.port)
    }

    /// An item whose website names the host. `samePort`: the website names the port asked for,
    /// or no port at all. When false it names the host with another port (a router's web
    /// page on 9443 for an SSH connection): often the same account, but not certainly.
    public struct Match: Equatable {
        public let item: OnePasswordListedItem
        public let samePort: Bool
    }

    /// The items with a website on `host`, best first: those that also name `port`, then those
    /// that name no port, then those that name the host with another port. With `port` nil,
    /// every website on the host counts as the same port.
    public static func matches(_ items: [OnePasswordListedItem], host: String,
                               port: Int?) -> [Match] {
        let wanted = normalized(host)
        guard !wanted.isEmpty else { return [] }
        var tiers: [[OnePasswordListedItem]] = [[], [], []]
        for item in items {
            var rank: Int?
            for url in item.urls {
                guard let named = hostAndPort(of: url), named.host == wanted else { continue }
                let r = port == nil || named.port == port ? 0 : (named.port == nil ? 1 : 2)
                rank = min(rank ?? r, r)
            }
            if let rank { tiers[rank].append(item) }
        }
        return tiers[0].map { Match(item: $0, samePort: true) }
            + tiers[1].map { Match(item: $0, samePort: true) }
            + tiers[2].map { Match(item: $0, samePort: false) }
    }

    /// The items of `matches`, in the same order.
    public static func items(_ items: [OnePasswordListedItem], host: String,
                             port: Int?) -> [OnePasswordListedItem] {
        matches(items, host: host, port: port).map(\.item)
    }

    /// Hosts compare without case, without IPv6 brackets and without a trailing dot.
    private static func normalized(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }
}
