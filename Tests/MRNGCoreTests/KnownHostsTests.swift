// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class KnownHostsTests: XCTestCase {
    private var library: URL!
    /// ~/Library/Application, where ssh kept the keys while the path had no quotes.
    private var stray: URL { library.appendingPathComponent("Application") }
    private var file: URL { library.appendingPathComponent("Application Support/mRemoteNXT/known_hosts") }

    private let web = "web01.example ssh-ed25519 AAAAone"
    private let port = "[db01.example]:2222 ecdsa-sha2-nistp256 AAAAtwo"
    private let address = "10.0.0.1 ssh-rsa AAAAthree"

    override func setUpWithError() throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("KnownHosts-\(UUID().uuidString)/Library")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: library.deletingLastPathComponent())
    }

    private func write(_ lines: [String], to url: URL) throws {
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testThePathGoesToSSHAsOneFile() {
        XCTAssertEqual(KnownHosts.options(file), ["-o", "UserKnownHostsFile=\"\(file.path)\"",
                                                  "-o", "StrictHostKeyChecking=accept-new"])
    }

    func testTheKeysAreBroughtFromTheOldPlace() throws {
        try write([web, port, address], to: stray)
        KnownHosts.bringKeys(to: file)
        XCTAssertEqual(read(file), "\(web)\n\(port)\n\(address)\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))
    }

    func testWithNothingToBringNothingIsMade() {
        KnownHosts.bringKeys(to: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// An older version, used again for a while, has met one server more, and one with a new key.
    func testWhatIsKnownOfAServerStays() throws {
        try write([web, port], to: file)
        try write(["web01.example ssh-ed25519 AAAAother", port, address, "web01.example ssh-rsa AAAAfour"], to: stray)
        KnownHosts.bringKeys(to: file)
        XCTAssertEqual(read(file), "\(web)\n\(port)\n\(address)\nweb01.example ssh-rsa AAAAfour\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))
    }

    func testTheLastLineIsNotJoinedToTheNext() throws {
        try Data(web.utf8).write(to: file)
        try write([address], to: stray)
        KnownHosts.bringKeys(to: file)
        XCTAssertEqual(read(file), "\(web)\n\(address)\n")
    }

    func testAnythingElseByThatNameIsLeftAlone() throws {
        for content in ["notes\n", "", "\(web)\nand a line that is not a key\n"] {
            try Data(content.utf8).write(to: stray)
            KnownHosts.bringKeys(to: file)
            XCTAssertEqual(read(stray), content)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        try FileManager.default.removeItem(at: stray)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: false)
        KnownHosts.bringKeys(to: file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
