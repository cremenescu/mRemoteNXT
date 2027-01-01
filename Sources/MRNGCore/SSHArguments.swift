// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// The machines of an SSH connection, written the way ssh and sftp take them.
///
/// Their names come from a file that may have been written by anyone, and to these programs some
/// names are more than a name:
/// - One that begins with a dash is an option, and `sftp -D` runs a command on this Mac.
/// - To sftp, what comes after a colon is a file on the server. It fetches that as soon as it has
///   logged on, and puts it wherever the rest of the name says.
/// - ssh puts the names of the jump hosts into a command, and a shell reads it.
///
/// A name that could be anything of the kind is refused, and the program is not started.
public enum SSHArguments {
    /// The name that was refused.
    public struct BadName: Error, Equatable {
        public let name: String
        /// It was for a jump host or its user, which cannot have all that the server's can.
        public var isJumpHost = false

        /// As it can be written in a terminal, which would act on a control character.
        public var shown: String {
            var shown = String.UnicodeScalarView()
            shown.append(contentsOf: name.unicodeScalars.map {
                CharacterSet.controlCharacters.contains($0) ? "\u{FFFD}" : $0
            })
            return String(shown)
        }
    }

    /// The server, for the end of ssh's command line. ssh reads no option past "--".
    public static func server(_ host: String, user: String) throws -> [String] {
        let machine = withoutBrackets(host)
        guard isHost(machine) else { throw BadName(name: host) }
        guard isUser(user) else { throw BadName(name: user) }
        return ["--", user.isEmpty ? machine : "\(user)@\(machine)"]
    }

    /// The same for sftp, which would read `[user@]host:file` as well.
    public static func sftpServer(_ host: String, user: String) throws -> [String] {
        let machine = withoutBrackets(host)
        guard isHost(machine), let written = beforeColon(machine) else { throw BadName(name: host) }
        guard isUser(user), !user.utf8.contains(UInt8(ascii: ":")) else { throw BadName(name: user) }
        return ["--", user.isEmpty ? written : "\(user)@\(written)"]
    }

    /// `-J [user@]host[:port],…`, in the order given, or nothing when there are no jump hosts.
    public static func jump(through hops: [(user: String, host: String, port: Int)]) throws -> [String] {
        guard !hops.isEmpty else { return [] }
        let list = try hops.map { hop in
            let machine = withoutBrackets(hop.host)
            guard isHost(machine), isPlain(machine), let written = beforeColon(machine) else {
                throw BadName(name: hop.host, isJumpHost: true)
            }
            guard isUser(hop.user), isPlain(hop.user) else { throw BadName(name: hop.user, isJumpHost: true) }
            // The port is left off when it is the default, because a chain reads better without
            // `:22` on every link.
            let hostPort = hop.port == 22 ? written : "\(written):\(hop.port)"
            return hop.user.isEmpty ? hostPort : "\(hop.user)@\(hostPort)"
        }
        return ["-J", list.joined(separator: ",")]
    }

    // MARK: - What a name may have in it

    /// What ssh itself takes on its command line, by ssh_valid_hostname in its readconf.c (10.7).
    /// Older ones take more.
    private static func isHost(_ name: String) -> Bool {
        isName(name, without: "'`\"$\\;&<>|(){},*?[] ")
    }

    /// The same by ssh_valid_ruser, except that a backslash may be in it and a dollar sign may end
    /// it, as in the names of a Windows domain. Since 10.6 ssh does not take those either.
    private static func isUser(_ name: String) -> Bool {
        isName(name, without: "'`\";&<>|(){}*?[]") && !name.utf8.contains(" -".utf8)
            && name.utf8.last != UInt8(ascii: "\\") && !name.utf8.dropLast().contains(UInt8(ascii: "$"))
    }

    /// By bytes, because ssh reads bytes: to Swift a dash or a colon with an accent over it is
    /// another character, and it would get through.
    private static func isName(_ name: String, without special: String) -> Bool {
        // ssh also takes an address here, and in `ssh://x%24` it reads a dollar sign.
        name.utf8.first != UInt8(ascii: "-") && !name.utf8.starts(with: "ssh://".utf8)
            && name.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F && !special.utf8.contains($0) }
    }

    /// Whether it comes out as it is from a shell, whichever that is, and from ssh, which replaces
    /// what follows a percent sign. In the list of jump hosts a comma ends one and a number sign
    /// ends them all.
    private static func isPlain(_ name: String) -> Bool {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@._-+:/")
        return name.unicodeScalars.allSatisfy { !$0.isASCII || plain.contains($0) }
    }

    // MARK: - IPv6 addresses

    /// An IPv6 address may have brackets around it in the file. ssh does not know them.
    private static func withoutBrackets(_ host: String) -> String {
        guard host.hasPrefix("["), host.hasSuffix("]") else { return host }
        let address = String(host.dropFirst().dropLast())
        return isIPv6(address) ? address : host
    }

    /// For where a colon ends the name of a machine: an IPv6 address goes in brackets, and nothing
    /// else has a colon in it.
    private static func beforeColon(_ host: String) -> String? {
        guard host.utf8.contains(UInt8(ascii: ":")) else { return host }
        return isIPv6(host) ? "[\(host)]" : nil
    }

    private static func isIPv6(_ text: String) -> Bool {
        // A link-local address says which interface it is on, as in fe80::1%en0.
        let parts = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        var address = in6_addr()
        return inet_pton(AF_INET6, String(parts[0]), &address) == 1
            && (parts.count == 1 || parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }
}
