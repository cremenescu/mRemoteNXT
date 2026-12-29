// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class ExecutablesTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("exe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func make(_ name: String, executable: Bool) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        return url
    }

    func testFindsInFixedPlacesBeforePath() throws {
        let other = dir.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let first = try make("tool", executable: true)
        let url = other.appendingPathComponent("tool")
        try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        XCTAssertEqual(Executables.find("tool", path: other.path, fixed: [dir.path])?.path, first.path)
        XCTAssertEqual(Executables.find("tool", path: other.path, fixed: [])?.path, url.path)
    }

    func testSkipsWhatCannotRun() throws {
        _ = try make("tool", executable: false)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("folder"), withIntermediateDirectories: true)
        XCTAssertNil(Executables.find("tool", path: dir.path, fixed: []))
        XCTAssertNil(Executables.find("folder", path: dir.path, fixed: []))
        XCTAssertNil(Executables.find("tool", path: "relative", fixed: []))
    }

    func testTelnetAlongPath() throws {
        let telnet = try make("telnet", executable: true)
        // On a Mac with telnet in /usr/bin or from Homebrew that one wins, which is right too.
        let found = Executables.telnet(path: dir.path)
        XCTAssertNotNil(found)
        if !FileManager.default.isExecutableFile(atPath: "/usr/bin/telnet"),
           !Executables.homebrewDirectories.contains(where: { FileManager.default.isExecutableFile(atPath: $0 + "/telnet") }) {
            XCTAssertEqual(found?.path, telnet.path)
        }
    }

    // MARK: - What telnet is given

    /// telnet reads its command line with getopt(3). These are its options, from the usage line
    /// of the telnet Homebrew installs (BSD, 308); -n takes the file it writes a trace to.
    private static let telnetOptions = "468EKLNS:X:cde:k:l:fFn:rs:uP:"

    /// What getopt(3) makes of `arguments`, the way telnet reads them: the options it finds, then
    /// the operands, which telnet takes for the host and the port.
    private func readAsTelnet(_ arguments: [String]) -> (options: String, operands: [String]) {
        var argv: [UnsafeMutablePointer<CChar>?] = (["telnet"] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        optreset = 1
        optind = 1
        opterr = 0
        var options = ""
        while true {
            let option = getopt(Int32(argv.count - 1), &argv, Self.telnetOptions)
            if option == -1 { break }
            options.append(Character(Unicode.Scalar(UInt8(truncatingIfNeeded: option))))
        }
        return (options, argv[Int(optind)..<(argv.count - 1)].map { String(cString: $0!) })
    }

    func testTelnetTakesNoHostForAnOption() {
        // The first ones are what a file written to do harm would hold: -n names a file for
        // telnet to empty, -l would take the port for a user name.
        for host in ["-n/tmp/trace", "-l", "--", "-", "router.example.com", "10.0.0.1", "fe80::1"] {
            let read = readAsTelnet(Executables.telnetArguments(host: host, port: 23))
            XCTAssertEqual(read.options, "", host)
            XCTAssertEqual(read.operands, [host, "23"], host)
        }
    }

    /// The same with the telnet this Mac has, when it has one.
    func testInstalledTelnetLeavesAFileNamedInTheHostAlone() throws {
        guard let telnet = Executables.telnet() else { throw XCTSkip("telnet is not installed") }
        let bait = dir.appendingPathComponent("bait")
        let host = "-n" + bait.path
        // What is left in the bait once telnet has run with `arguments`.
        func baitAfter(_ arguments: [String]) throws -> String {
            try "untouched".write(to: bait, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = telnet
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return try String(contentsOf: bait, encoding: .utf8)
        }
        // The host alone, as an option: telnet empties the bait, then finds nothing to connect
        // to, so this stays off the network. It shows this telnet has the -n the test is about.
        let readAsOption = try baitAfter([host])
        try XCTSkipUnless(readAsOption.isEmpty, "this telnet has no -n")
        XCTAssertEqual(try baitAfter(Executables.telnetArguments(host: host, port: 23)), "untouched")
    }
}
