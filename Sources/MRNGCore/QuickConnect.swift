// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// mRemoteNG's Quick Connect: a host typed into the toolbar, connected to straight away
/// without becoming part of the configuration.
///
/// What can be typed, all parts but the host optional:
///
///     [protocol://][user@]host[:port]
///
/// `host` is a name, an IPv4 address, or an IPv6 address — in brackets when a port follows
/// (`[fe80::1]:2222`), as in a URL. `protocol` is one of `protocols`, in any case, and
/// `ssh` stands for SSH2. A trailing path (`http://host/page`) is dropped: a connection
/// has a host and a port, nothing more.
public struct QuickConnectAddress: Equatable {
    public var protocolType: String?
    public var user: String
    public var host: String
    public var port: Int?

    public init(protocolType: String? = nil, user: String = "", host: String, port: Int? = nil) {
        self.protocolType = protocolType
        self.user = user
        self.host = host
        self.port = port
    }

    /// The protocols Quick Connect offers, in the order its menu lists them. IntApp needs an
    /// External Tool to name and SSH1 is gone from OpenSSH, so neither is here.
    public static let protocols = ["RDP", "VNC", "SSH2", "Telnet", "HTTP", "HTTPS"]

    /// nil when there is no host in it, or the port is not a number from 1 to 65535.
    public static func parse(_ text: String) -> QuickConnectAddress? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var proto: String?
        if let r = rest.range(of: "://") {
            let scheme = rest[..<r.lowerBound].lowercased()
            guard let known = protocolType(forScheme: scheme) else { return nil }
            proto = known
            rest = String(rest[r.upperBound...])
        }
        // A path or a query after the host is not part of the address.
        if let cut = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            rest = String(rest[..<cut])
        }
        var user = ""
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = String(rest[rest.index(after: at)...])
        }
        var host = rest
        var port: Int?
        if rest.hasPrefix("[") {
            // [IPv6] or [IPv6]:port
            guard let close = rest.firstIndex(of: "]") else { return nil }
            host = String(rest[rest.index(after: rest.startIndex)..<close])
            let after = rest[rest.index(after: close)...]
            if !after.isEmpty {
                guard after.hasPrefix(":"), let p = validPort(after.dropFirst()) else { return nil }
                port = p
            }
        } else if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            // host:port. Two colons or more is a bare IPv6 address, which has no port.
            host = String(rest[..<colon])
            guard let p = validPort(rest[rest.index(after: colon)...]) else { return nil }
            port = p
        }
        guard !host.isEmpty, !host.contains(where: \.isWhitespace) else { return nil }
        return QuickConnectAddress(protocolType: proto, user: user, host: host, port: port)
    }

    /// The protocol a scheme in front of the address names, if it names one Quick Connect has.
    public static func protocolType(forScheme scheme: String) -> String? {
        let s = scheme.lowercased()
        if s == "ssh" { return "SSH2" }
        return protocols.first { $0.lowercased() == s }
    }

    /// The protocol a standard port stands for: 3389 RDP, 5900 VNC, 22 SSH2, 23 Telnet,
    /// 80 HTTP, 443 HTTPS. nil for any other port.
    public static func protocolType(forPort port: Int) -> String? {
        protocols.first { MRNGNode.defaultPort(for: $0) == port }
    }

    /// The protocol Return connects with, decided in this order: a scheme in front of the
    /// address, then a standard port, then the protocol the address was last used with in
    /// `history` (newest first), and failing that `shown`, the one beside the field.
    /// nil when the text is not an address.
    public static func protocolToConnect(_ text: String, history: [QuickConnectHistoryEntry],
                                         shown: String) -> String? {
        guard let address = parse(text) else { return nil }
        if let p = address.protocolType { return p }
        if let port = address.port, let p = protocolType(forPort: port) { return p }
        if let p = address.lastUsedProtocol(in: history) { return p }
        return shown
    }

    /// The protocol of the newest history entry for this address. Without a port typed, an
    /// entry for the same host with any port counts too: the port in it is usually the one
    /// choosing its protocol wrote into the field.
    public func lastUsedProtocol(in history: [QuickConnectHistoryEntry]) -> String? {
        let typed = withoutProtocol.lowercased()
        if let entry = history.first(where: { $0.address.lowercased() == typed }) {
            return entry.protocolType
        }
        guard port == nil else { return nil }
        return history.first { entry in
            guard let other = QuickConnectAddress.parse(entry.address) else { return false }
            return other.host.lowercased() == host.lowercased()
                && other.user.lowercased() == user.lowercased()
        }?.protocolType
    }

    /// The field's text once `protocolType` is chosen beside it: without a scheme in front
    /// (the button says the protocol now), and with the protocol's standard port when no
    /// port is typed. A typed port stays; `filledPort`, a port written in by an earlier
    /// choice, is replaced by the new protocol's. nil when the text is not an address.
    public static func text(_ text: String, choosing protocolType: String, filledPort: Int?) -> String? {
        guard var address = parse(text) else { return nil }
        if address.port == nil || address.port == filledPort {
            address.port = MRNGNode.defaultPort(for: protocolType)
        }
        return address.withoutProtocol
    }

    /// The picture from mRemoteNG's icon set that stands for a protocol. The set has none
    /// for VNC, so VNC gets the workstation it usually shows.
    public static func iconName(for protocolType: String) -> String {
        switch protocolType {
        case "RDP": return "Remote Desktop"
        case "SSH1", "SSH2": return "SSH"
        case "Telnet": return "Telnet"
        case "HTTP", "HTTPS": return "Web Server"
        case "VNC": return "Workstation"
        default: return "mRemoteNG"
        }
    }

    private static func validPort<S: StringProtocol>(_ s: S) -> Int? {
        guard let p = Int(s), (1...65535).contains(p) else { return nil }
        return p
    }

    /// The host and port, as the tab's title shows them: the port only when one was typed.
    /// An IPv6 address with a port goes in brackets, so the two can be told apart.
    public var hostAndPort: String {
        guard let port else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// The text again, without the protocol: what goes back into the field.
    public var withoutProtocol: String {
        user.isEmpty ? hostAndPort : "\(user)@\(hostAndPort)"
    }

    /// The connection to open: not in any file, named after what was typed.
    public func makeConnection(protocolType: String) -> MRNGNode {
        let node = MRNGNode.makeConnection(name: hostAndPort, protocolType: protocolType, hostname: host)
        node.attributes["Port"] = String(port ?? MRNGNode.defaultPort(for: protocolType))
        // The protocol's picture, not the mRemoteNG icon every new connection starts with.
        node.attributes["Icon"] = Self.iconName(for: protocolType)
        var name = user
        var domain = ""
        // DOMAIN\user, the way the editor splits it.
        if let r = name.range(of: "\\") {
            domain = String(name[..<r.lowerBound])
            name = String(name[r.upperBound...])
        }
        node.attributes["Username"] = name
        node.attributes["Domain"] = domain
        return node
    }
}

/// One Quick Connect that was made, remembered so it can be picked again.
public struct QuickConnectHistoryEntry: Codable, Equatable {
    /// As typed, without the protocol: `[user@]host[:port]`.
    public var address: String
    public var protocolType: String
    /// The 1Password item logged on with (an `op://` reference), nil when the logon was typed.
    /// Only the reference: it names the item, it holds no secret.
    public var onePassword: String?

    public init(address: String, protocolType: String, onePassword: String? = nil) {
        self.address = address
        self.protocolType = protocolType
        self.onePassword = onePassword
    }

    /// How it is listed and put back into the field: `ssh2://root@host:2222`. Typing it
    /// that way gives the same connection, so the field needs no second way of reading it.
    public var text: String { "\(protocolType.lowercased())://\(address)" }

    /// The newest first, each address and protocol once, at most `limit`. The same host
    /// over two protocols is two entries: it is two different connections.
    public static func adding(_ entry: QuickConnectHistoryEntry, to history: [QuickConnectHistoryEntry],
                              limit: Int = 20) -> [QuickConnectHistoryEntry] {
        let others = history.filter { $0.text.lowercased() != entry.text.lowercased() }
        return Array(([entry] + others).prefix(limit))
    }
}
