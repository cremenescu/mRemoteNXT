// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// An External Tool's command line made ready for `/bin/sh -c`, and the environment it needs.
///
/// The command line is the user's, written in Settings, but the values its macros stand for come
/// from the connection, and connection files are handed around between people. So no value is
/// written into the command: each one travels in an environment variable, and its macro becomes
/// a reference to that variable, written for the quotes the macro stands in. The shell does not
/// read the result of an expansion as code, so a host or a name reaches the program whole, as one
/// argument, wherever the macro is: `ping %Host%`, `echo "%Host%"` and `echo '%Name%'` alike.
///
/// What the program does with the value is its own affair: `ssh` with a command for the server,
/// `sh -c`, `eval` and the shell's arithmetic read their argument as code, as they would anything
/// typed there.
public struct ToolCommand {
    /// What a macro stands for, named by the environment variable that carries it.
    public enum Value: String, CaseIterable {
        case host = "MRNG_HOST"
        case username = "MRNG_USERNAME"
        case port = "MRNG_PORT"
        case domain = "MRNG_DOMAIN"
        case name = "MRNG_NAME"
        case description = "MRNG_DESCRIPTION"
        case password = "MRNG_PASSWORD"
    }

    /// The macros, matched exactly as written here, case included.
    public static let macros: [(token: String, value: Value)] = [
        ("%Host%", .host), ("%Hostname%", .host),
        ("%Username%", .username), ("%User%", .username),
        ("%Port%", .port), ("%Domain%", .domain),
        ("%Name%", .name), ("%Description%", .description),
        ("%Password%", .password),
    ]

    /// The template with a reference in place of each macro. It holds no value, so it is the same
    /// whatever the connection.
    public let command: String
    /// The variables `command` refers to, each with its value, and nothing else: a password the
    /// template does not ask for stays out. A value missing from `values` is empty.
    public let environment: [String: String]

    public init(template: String, values: [Value: String]) {
        let (command, used) = Self.rewrite(template)
        self.command = command
        environment = Dictionary(uniqueKeysWithValues: used.map { ($0.rawValue, values[$0] ?? "") })
    }

    // MARK: - Reading the template as the shell does

    /// How the shell reads the command line at a given point.
    private enum Context {
        /// Unquoted: the command line itself, or the inside of `$( … )`, which is a command line
        /// of its own. `parens` counts the parentheses opened inside it, so the one that closes
        /// `$( … )` is told apart from a subshell's.
        case plain(parens: Int)
        /// `' … '`: nothing is special but the closing quote.
        case single
        /// `$' … '`: as `' … '`, except that a backslash escapes the character after it.
        case ansiC
        /// `" … "`: `$` and the backquote keep their meaning, and a backslash escapes only `$`,
        /// the backquote, `"`, `\` and a line break.
        case double
    }

    private static let tokens: [(bytes: [UInt8], value: Value)] = macros.map { (Array($0.token.utf8), $0.value) }

    /// The reference that stands for `value` in `context`, expanding to the value as one word.
    private static func reference(to value: Value, in context: Context) -> String {
        let name = value.rawValue
        switch context {
        case .plain: return "\"$\(name)\""
        // Already in double quotes; the braces keep a letter that follows the macro out of the name.
        case .double: return "${\(name)}"
        // These quotes expand nothing: close them, expand in double quotes, open them again.
        case .single: return "'\"$\(name)\"'"
        case .ansiC: return "'\"$\(name)\"$'"
        }
    }

    /// The command line, and the values it refers to.
    ///
    /// Reads the template a byte at a time, the way `/bin/sh` does: every character the shell
    /// gives a meaning to is ASCII, and no byte of a longer UTF-8 character is. Backquotes are
    /// not followed: a macro between them is read as if they were not there, which in double
    /// quotes splits its value at spaces but still never runs it.
    private static func rewrite(_ template: String) -> (String, Set<Value>) {
        let bytes = Array(template.utf8)
        // Bytes, decoded once at the end: a slice may end inside a longer character.
        var out: [UInt8] = []
        var used = Set<Value>()
        var stack: [Context] = [.plain(parens: 0)]

        func macro(at index: Int) -> (length: Int, value: Value)? {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "%") else { return nil }
            return tokens.first { bytes[index...].starts(with: $0.bytes) }.map { ($0.bytes.count, $0.value) }
        }

        var i = 0
        while i < bytes.count {
            if let found = macro(at: i) {
                used.insert(found.value)
                out += reference(to: found.value, in: stack[stack.count - 1]).utf8
                i += found.length
                continue
            }
            let c = Unicode.Scalar(bytes[i])
            let next = i + 1 < bytes.count ? Unicode.Scalar(bytes[i + 1]) : nil
            // How many bytes from here go out unchanged.
            var take = 1
            switch stack[stack.count - 1] {
            case .plain(let parens):
                switch c {
                // Takes the next character with it, whatever it is: `\%Name%` is not a macro.
                case "\\": take = 2
                case "'": stack.append(.single)
                case "\"": stack.append(.double)
                case "$" where next == "'": stack.append(.ansiC); take = 2
                case "$" where next == "(": stack.append(.plain(parens: 0)); take = 2
                // A `$` the shell takes as it is would make `$"…"` of the reference that follows.
                case "$" where macro(at: i + 1) != nil: out += "\\$".utf8; take = 0
                case "(": stack[stack.count - 1] = .plain(parens: parens + 1)
                case ")" where parens > 0: stack[stack.count - 1] = .plain(parens: parens - 1)
                case ")" where stack.count > 1: stack.removeLast()
                default: break
                }
            case .single:
                if c == "'" { stack.removeLast() }
            case .ansiC:
                if c == "\\" { take = 2 } else if c == "'" { stack.removeLast() }
            case .double:
                switch c {
                case "\\" where next.map({ "$`\"\\\n".unicodeScalars.contains($0) }) == true: take = 2
                // A backslash that escapes nothing is itself, but it would escape the reference's `$`.
                case "\\" where macro(at: i + 1) != nil: out += "\\\\".utf8; take = 0
                case "\"": stack.removeLast()
                case "$" where next == "(": stack.append(.plain(parens: 0)); take = 2
                // `$${…}` would be the shell's process id.
                case "$" where macro(at: i + 1) != nil: out += "\\$".utf8; take = 0
                default: break
                }
            }
            if take > 0 {
                let end = min(i + take, bytes.count)
                out += bytes[i..<end]
                i = end
            } else {
                i += 1
            }
        }
        return (String(decoding: out, as: UTF8.self), used)
    }
}
