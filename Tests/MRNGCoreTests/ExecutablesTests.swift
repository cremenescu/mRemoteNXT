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
}
