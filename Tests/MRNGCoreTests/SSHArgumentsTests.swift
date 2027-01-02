// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

/// The arguments are given to the ssh and the sftp of this Mac, which tell how they read them.
/// Nothing here connects to anything or reads what is in ~/.ssh.
final class SSHArgumentsTests: XCTestCase {
    private var dir: URL!
    /// Stands in for the ssh that sftp starts, or that ssh starts for a jump host, and writes down
    /// what it is given.
    private var ssh: URL { dir.appendingPathComponent("ssh") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > given\n".write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func run(_ program: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        // No SHELL, as in a tab of the app.
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.currentDirectoryURL = dir
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: said, as: UTF8.self)
    }

    /// The settings ssh would connect with. -G has it write them and stop there.
    private func readBySSH(_ arguments: [String]) throws -> [String: String] {
        let lines = try run("/usr/bin/ssh", ["-G", "-F", "none"] + arguments).split(separator: "\n")
        return Dictionary(lines.map { line in
            let words = line.split(separator: " ", maxSplits: 1).map(String.init)
            return (words[0], words.count > 1 ? words[1] : "")
        }, uniquingKeysWith: { first, _ in first })
    }

    /// What the stand-in is given when this is run.
    private func given(by program: String, _ arguments: [String]) throws -> [String] {
        let file = dir.appendingPathComponent("given")
        try? FileManager.default.removeItem(at: file)
        _ = try run(program, arguments)
        return try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").dropLast()
    }

    private func word(after option: String, in words: [String]) -> String? {
        words.firstIndex(of: option).map { words[$0 + 1] }
    }

    /// The user and the server as sftp tells them to its ssh.
    private func readBySFTP(_ arguments: [String]) throws -> (user: String?, host: String?) {
        let words = try given(by: "/usr/bin/sftp", ["-S", ssh.path] + arguments)
        return (word(after: "-l", in: words), word(after: "--", in: words))
    }

    /// The jump hosts as they come out of the shells, in the order of the list. ssh starts itself
    /// under the name it was started with, which here is the stand-in's.
    private func readByJumping(_ arguments: [String]) throws -> [String] {
        var left = arguments, hops: [String] = []
        while !left.isEmpty {
            let words = try given(by: "/bin/bash", ["-c", #"exec -a "$0" /usr/bin/ssh "$@""#, ssh.path, "-F", "none"]
                                  + left + ["--", "server"])
            hops.insert("\(word(after: "-l", in: words) ?? "") \(words.last ?? "") \(word(after: "-p", in: words) ?? "")", at: 0)
            left = word(after: "-J", in: words).map { ["-J", $0] } ?? []
        }
        return hops
    }

    // MARK: - Names that are only names

    private let servers = ["server.example.com", "web_1+x", "10.0.0.1", "::1", "fe80::1%en0"]
    private let users = ["ops", "EXAMPLE\\ops", "ops@example.com", "First Last", "svc$", "ops%h", "bjørn"]
    private var pairs: [(server: String, user: String)] { servers.map { ($0, "ops") } + users.map { ("server", $0) } }

    func testTheServerStandsWhereNoOptionIsRead() throws {
        XCTAssertEqual(try SSHArguments.server("10.0.0.1", user: "ops"), ["--", "ops@10.0.0.1"])
        XCTAssertEqual(try SSHArguments.server("::1", user: ""), ["--", "::1"])
        XCTAssertEqual(try SSHArguments.server("[::1]", user: "ops"), ["--", "ops@::1"])
        XCTAssertEqual(try SSHArguments.sftpServer("10.0.0.1", user: ""), ["--", "10.0.0.1"])
        XCTAssertEqual(try SSHArguments.sftpServer("::1", user: "ops"), ["--", "ops@[::1]"])
    }

    func testSSHReadsTheNamesAsTheyAre() throws {
        for (server, user) in pairs {
            let read = try readBySSH(SSHArguments.server(server, user: user))
            XCTAssertEqual(read["hostname"], server, user)
            XCTAssertEqual(read["user"], user, server)
        }
        XCTAssertEqual(try readBySSH(SSHArguments.server("::1", user: ""))["hostname"], "::1")
    }

    func testSFTPReadsTheNamesAsTheyAre() throws {
        for (server, user) in pairs {
            let read = try readBySFTP(SSHArguments.sftpServer(server, user: user))
            XCTAssertEqual(read.host, server, user)
            XCTAssertEqual(read.user, user, server)
        }
        let read = try readBySFTP(SSHArguments.sftpServer("[::1]", user: ""))
        XCTAssertEqual(read.host, "::1")
        XCTAssertNil(read.user)
    }

    func testTheJumpHostsInTheOrderGiven() throws {
        XCTAssertEqual(try SSHArguments.jump(through: [
            (user: "", host: "gate.example.com", port: 22), (user: "ops@example.com", host: "10.0.0.1", port: 2222),
            (user: "ops", host: "::1", port: 2200), (user: "ops", host: "[::1]", port: 22),
        ]), ["-J", "gate.example.com,ops@example.com@10.0.0.1:2222,ops@[::1]:2200,ops@[::1]"])
        XCTAssertEqual(try SSHArguments.jump(through: []), [])
    }

    func testTheJumpHostsComeOutOfTheShellsAsTheyAre() throws {
        // The first of three goes through three shells, the second through two and the last through one.
        let hosts = ["gate.example.com", "web_1+x", "10.0.0.1", "::1", "2001:db8::1", "gate"]
        let users = ["ops", "ops@example.com", "EXAMPLE+ops", "EXAMPLE/ops", "a:b", "x_y-z.1", "bjørn", "ops"]
        for start in [0, 3, 6] {
            let hops = (start..<start + 3).map { (user: users[$0 % users.count], host: hosts[$0 % hosts.count], port: 2200 + $0) }
            XCTAssertEqual(try readByJumping(SSHArguments.jump(through: hops)), hops.map { "\($0.user) \($0.host) \($0.port)" })
        }
        XCTAssertEqual(try readByJumping(SSHArguments.jump(through: [(user: "", host: "gate", port: 22)])), [" gate "])
    }

    // MARK: - Names that are more than that

    /// Checks that `name` is refused, and that it is the one that is reported.
    private func refused(_ name: String, line: UInt = #line, _ arguments: () throws -> [String]) {
        XCTAssertThrowsError(try arguments(), name, line: line) {
            XCTAssertEqual($0 as? SSHArguments.BadName, .init(name: name), line: line)
        }
    }

    /// The same for a name as a jump host's, or its user's.
    private func refusedForAJump(_ name: String, host: Bool = true, user: Bool = true, line: UInt = #line) {
        for (there, hop) in [(host, (user: "ops", host: name, port: 22)), (user, (user: name, host: "gate", port: 22))] where there {
            XCTAssertThrowsError(try SSHArguments.jump(through: [(user: "ops", host: "first", port: 22), hop]), name, line: line) {
                XCTAssertEqual($0 as? SSHArguments.BadName, .init(name: name, isJumpHost: true), line: line)
            }
        }
    }

    func testANameThatIsAnOptionOrACommandIsRefused() {
        let anywhere = ["-D/usr/bin/true", "-oProxyCommand=/usr/bin/true", "-", "--", "-\u{301}D", "x -oProxyCommand=true",
                        "$(true)", "`true`", "x;true", "x|true", "x&true", "x\ntrue", "x\u{7F}", "x'x", "x\"x", "x<x", "x{x",
                        "$x", "x$x", "x$$", "x\\", "x*", "x?", "[x]", "ssh://x"]
        for name in anywhere + ["x x", "x,x", "x$", "x\\x"] {
            refused(name) { try SSHArguments.server(name, user: "ops") }
            refused(name) { try SSHArguments.sftpServer(name, user: "ops") }
        }
        for name in anywhere {
            refused(name) { try SSHArguments.server("server", user: name) }
            refused(name) { try SSHArguments.sftpServer("server", user: name) }
            refusedForAJump(name)
        }
    }

    func testAJumpHostHasNothingInItsNameThatAShellCouldChange() {
        for character in " !\"#$%&'()*,;<=>?[\\]^`{|}~" {
            refusedForAJump("x\(character)")
            refusedForAJump("x\(character)x")
        }
        refusedForAJump("x$IFS-oProxyCommand=true")
        refusedForAJump("fe80::1%en0", user: false)
        refusedForAJump("gate:22", user: false)
    }

    func testANameWithAFileInItIsNotForSFTP() {
        // The accent makes another character of the colon, and sftp would still see the colon.
        for name in ["server:/etc/file", "server:2222", "server:\u{301}/etc/file", ":/etc/file", "[server]:/etc/file",
                     "[::1]:/etc/file", "[::1]:/etc/file]", "::1]:/etc/file", "[::1%en0]:/etc/file]", "sftp://server/etc/file"] {
            refused(name) { try SSHArguments.sftpServer(name, user: "ops") }
        }
        for name in ["ops:/etc/file", "ops:\u{301}/etc/file", "sftp://ops"] {
            refused(name) { try SSHArguments.sftpServer("server", user: name) }
        }
    }

    /// The reason for all this, with the sftp of this Mac: what it does when it is given such names.
    func testSFTPTakesTheseNamesForMore() throws {
        let bait = dir.appendingPathComponent("bait")
        _ = try run("/usr/bin/sftp", ["-D/usr/bin/touch " + bait.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: bait.path), "it runs the command")
        XCTAssertEqual(try readBySFTP(["--", "ops@server:/etc/file"]).host, "server", "the rest is a file")
    }

    func testARefusedNameIsShownWithoutWhatATerminalActsOn() {
        XCTAssertEqual(SSHArguments.BadName(name: "x\u{1B}]0;y\u{7}\n\u{202E}é").shown,
                       "x\u{FFFD}]0;y\u{FFFD}\u{FFFD}\u{FFFD}é")
    }
}
