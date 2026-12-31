// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Finds command line programs the app runs but macOS does not always ship.
public enum Executables {
    /// Where Homebrew links its programs, on Apple silicon and on Intel.
    public static let homebrewDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// The first executable file called `name` in `fixed`, then along `path`. An app started
    /// from the Finder gets only the system's PATH, which is why the fixed places come first.
    public static func find(_ name: String,
                            path: String? = ProcessInfo.processInfo.environment["PATH"],
                            fixed: [String] = homebrewDirectories) -> URL? {
        let fromPath = (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        for dir in fixed + fromPath {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// telnet: macOS has not shipped it since High Sierra, so it comes from Homebrew
    /// (`brew install telnet`). /usr/bin is still tried first for a system that has one.
    public static func telnet(path: String? = ProcessInfo.processInfo.environment["PATH"]) -> URL? {
        find("telnet", path: path, fixed: ["/usr/bin"] + homebrewDirectories)
    }

    /// What telnet is given to reach `host` on `port`. The host comes from a file that may have
    /// been written by anyone, so "--" goes in front of it and telnet reads no option past that
    /// point. Without it a host such as "-n<path>" is telnet's -n, which empties that file to
    /// write a trace into it, before connecting and whether or not the connection works.
    public static func telnetArguments(host: String, port: Int) -> [String] {
        ["--", host, "\(port)"]
    }
}
