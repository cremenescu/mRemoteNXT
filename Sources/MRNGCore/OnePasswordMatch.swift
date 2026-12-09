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

    /// The items with a website on `host`, best first: those that also name `port`, then those
    /// that name no port. A website with another port is a different service and is left out.
    /// With `port` nil, every website on the host counts.
    public static func items(_ items: [OnePasswordListedItem], host: String,
                             port: Int?) -> [OnePasswordListedItem] {
        let wanted = normalized(host)
        guard !wanted.isEmpty else { return [] }
        var exact: [OnePasswordListedItem] = [], hostOnly: [OnePasswordListedItem] = []
        for item in items {
            var rank: Int?
            for url in item.urls {
                guard let named = hostAndPort(of: url), named.host == wanted else { continue }
                if port == nil || named.port == port { rank = 0; break }
                if named.port == nil { rank = 1 }
            }
            switch rank {
            case 0: exact.append(item)
            case 1: hostOnly.append(item)
            default: break
            }
        }
        return exact + hostOnly
    }

    /// Hosts compare without case, without IPv6 brackets and without a trailing dot.
    private static func normalized(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }
}
