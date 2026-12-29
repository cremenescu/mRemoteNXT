// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

/// Shells stand in for ssh here: like it, they open /dev/tty to ask something, one under the
/// other in the same terminal.
final class SSHPromptTests: XCTestCase {
    private let shell = "/bin/bash"
    private let asks = "exec 3<>/dev/tty; echo ready; read -r answer <&3"

    /// `command` in a shell of its own. Something has to follow it: a shell becomes its last
    /// command instead of starting it.
    private func inItsOwn(_ command: String) -> String {
        "\(shell) -c '\(command.replacingOccurrences(of: "'", with: #"'\''"#))'"
    }

    /// Which machine is asking while `command` runs in a terminal, once it says it is ready.
    private func machineAsking(while command: String, ssh: String? = nil) throws -> Int? {
        // An input that never ends: at the end of it, `script` would end what it runs.
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", shell, "-c", command]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        defer { withExtendedLifetime(input) { process.terminate(); process.waitUntilExit() } }
        var said = ""
        while !said.contains("ready") {
            let data = output.fileHandleForReading.availableData
            guard !data.isEmpty else { XCTFail("it ended first: \(said)"); return nil }
            said += String(decoding: data, as: UTF8.self)
        }
        return SSHPrompt.machineAsking(under: process.processIdentifier, ssh: ssh ?? shell)
    }

    func testTheServerAsks() throws {
        XCTAssertEqual(try machineAsking(while: asks), 0)
    }

    func testAJumpHostAsks() throws {
        XCTAssertEqual(try machineAsking(while: inItsOwn(asks) + "; true"), 1)
        XCTAssertEqual(try machineAsking(while: inItsOwn(inItsOwn(asks) + "; true") + "; true"), 2)
    }

    /// The jump host is still there, connected, while the server asks.
    func testTheServerAsksThroughAJumpHost() throws {
        XCTAssertEqual(try machineAsking(while: inItsOwn("sleep 20; true") + " & " + asks), 0)
    }

    func testNobodyAsks() throws {
        XCTAssertNil(try machineAsking(while: "echo ready; sleep 20; true"))
    }

    /// Something that is not ssh, such as the program of a ProxyCommand.
    func testSomethingElseAsks() throws {
        XCTAssertNil(try machineAsking(while: asks, ssh: "/usr/bin/ssh"))
    }

    func testAProcessThatIsGone() {
        XCTAssertNil(SSHPrompt.machineAsking(under: -1))
    }
}
