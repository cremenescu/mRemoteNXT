// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Finds the 1Password items that go with a host: for a connection that has no item of its own
/// (Quick Connect), and for the item picker. Only `op item list` is read, so nothing secret is
/// involved.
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
    /// that name no port, then those that name the host with another port (a router's web page
    /// on 9443 for an SSH connection). With `port` nil, every website on the host counts as the
    /// same port.
    public static func items(_ items: [OnePasswordListedItem], host: String,
                             port: Int?) -> [OnePasswordListedItem] {
        let wanted = normalized(host)
        guard !wanted.isEmpty else { return [] }
        return ranked(items) { rank($0, host: wanted, port: port) }
    }

    /// What the item picker puts first for a connection: the items above and, after them, those
    /// that only have the host in their name. Of items that fit equally well, the ones with the
    /// connection's user name come first.
    public static func suggestions(_ items: [OnePasswordListedItem], host: String, port: Int?,
                                   username: String) -> [OnePasswordListedItem] {
        let wanted = normalized(host)
        guard !wanted.isEmpty else { return [] }
        return ranked(items) { item in
            guard let rank = rank(item, host: wanted, port: port) ?? (names(item.title, wanted) ? 3 : nil)
            else { return nil }
            let sameUser = !username.isEmpty && item.detail.caseInsensitiveCompare(username) == .orderedSame
            return 2 * rank + (sameUser ? 0 : 1)
        }
    }

    /// What tells an item from another one of the same name: the website on `host`, or the
    /// first one it has, without the scheme and the page. Empty when it has none.
    public static func website(of item: OnePasswordListedItem, host: String = "") -> String {
        let wanted = normalized(host), named = item.urls.compactMap(hostAndPort(of:))
        guard let shown = named.first(where: { $0.host == wanted }) ?? named.first else { return "" }
        guard let port = shown.port else { return shown.host }
        return (shown.host.contains(":") ? "[\(shown.host)]" : shown.host) + ":\(port)"
    }

    private static func rank(_ item: OnePasswordListedItem, host: String, port: Int?) -> Int? {
        item.urls.compactMap { url in
            guard let named = hostAndPort(of: url), named.host == host else { return nil }
            return port == nil || named.port == port ? 0 : (named.port == nil ? 1 : 2)
        }.min()
    }

    /// The items that have a rank, lowest first; those of one rank stay in the order they were.
    private static func ranked(_ items: [OnePasswordListedItem],
                               by rank: (OnePasswordListedItem) -> Int?) -> [OnePasswordListedItem] {
        let fitting = items.compactMap { item in rank(item).map { (rank: $0, item: item) } }
        return Dictionary(grouping: fitting, by: \.rank).sorted { $0.key < $1.key }
            .flatMap { $0.value.map(\.item) }
    }

    /// Whether a title has the host in it, whole: "10.0.1.1 (admin)" names 10.0.1.1, and
    /// "10.0.1.11" does not. A name goes on with letters and dashes, an address does not.
    private static func names(_ title: String, _ host: String) -> Bool {
        let isName = host.contains(where: \.isLetter)
        return title.lowercased().split { c in
            !(c.isNumber || c == "." || (isName && (c.isLetter || c == "-" || c == "_")))
        }.contains { normalized(String($0)) == host }
    }

    /// Hosts compare without case, without IPv6 brackets and without a trailing dot.
    private static func normalized(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }
}
