// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// The keys of the SSH servers the app has been to, in a file of its own. A server seen for the
/// first time is taken without a question; one whose key has changed is refused.
public enum KnownHosts {
    public static func options(_ file: URL) -> [String] {
        // ssh splits option values at spaces, and the path has one.
        ["-o", "UserKnownHostsFile=\"\(file.path)\"", "-o", "StrictHostKeyChecking=accept-new"]
    }

    /// Up to 0.10.0 the path went to ssh without the quotes, and ssh kept the keys in the file
    /// named by its part before the space: ~/Library/Application. This brings them to `file`.
    /// Without them every server would be new, and its key taken without a question.
    public static func bringKeys(to file: URL) {
        guard let space = file.path.firstIndex(of: " ") else { return }
        let stray = URL(fileURLWithPath: String(file.path[..<space]))
        guard let found = try? String(contentsOf: stray, encoding: .utf8), hasOnlyKeys(found) else { return }
        do {
            guard let known = try? String(contentsOf: file, encoding: .utf8) else {
                return try FileManager.default.moveItem(at: stray, to: file)
            }
            // Both are there when an older version was used again for a while. What `file` says
            // of a server stays; the servers it does not have are added.
            let servers = Set(lines(known).map(server))
            let missing = lines(found).filter { !servers.contains(server($0)) }
            if !missing.isEmpty {
                let end = try FileHandle(forWritingTo: file)
                defer { try? end.close() }
                try end.seekToEnd()
                let start = known.isEmpty || known.hasSuffix("\n") ? "" : "\n"
                try end.write(contentsOf: Data((start + missing.joined(separator: "\n") + "\n").utf8))
            }
            try FileManager.default.removeItem(at: stray)
        } catch {
            NSLog("mRemoteNXT: the SSH servers' keys stay in %@: %@", stray.path, error.localizedDescription)
        }
    }

    private static func lines(_ text: String) -> [Substring] {
        text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
    }

    /// Whether it is ssh's: "server type key" on every line. Keys start with AAAA, from the
    /// length of their type.
    private static func hasOnlyKeys(_ text: String) -> Bool {
        let lines = lines(text)
        return !lines.isEmpty && lines.allSatisfy { line in
            line.split(separator: " ").dropFirst(2).contains { $0.hasPrefix("AAAA") }
        }
    }

    /// The server and the type of its key.
    private static func server(_ line: Substring) -> String {
        line.split(separator: " ").prefix(2).joined(separator: " ")
    }
}
