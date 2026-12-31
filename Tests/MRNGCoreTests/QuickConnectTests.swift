// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class QuickConnectTests: XCTestCase {
    private func parse(_ s: String) -> QuickConnectAddress? { QuickConnectAddress.parse(s) }

    func testHostAlone() {
        XCTAssertEqual(parse("server01"), QuickConnectAddress(host: "server01"))
        XCTAssertEqual(parse("  srv.example.com \n"), QuickConnectAddress(host: "srv.example.com"))
        XCTAssertEqual(parse("10.0.0.5"), QuickConnectAddress(host: "10.0.0.5"))
    }

    func testPort() {
        XCTAssertEqual(parse("10.0.0.5:21231"), QuickConnectAddress(host: "10.0.0.5", port: 21231))
        XCTAssertNil(parse("host:"))
        XCTAssertNil(parse("host:abc"))
        XCTAssertNil(parse("host:0"))
        XCTAssertNil(parse("host:70000"))
    }

    func testUserAndProtocol() {
        XCTAssertEqual(parse("ssh://root@host:2222"),
                       QuickConnectAddress(protocolType: "SSH2", user: "root", host: "host", port: 2222))
        XCTAssertEqual(parse("RDP://CORP\\admin@dc1"),
                       QuickConnectAddress(protocolType: "RDP", user: "CORP\\admin", host: "dc1"))
        XCTAssertEqual(parse("https://web.local:8443/admin?x=1"),
                       QuickConnectAddress(protocolType: "HTTPS", host: "web.local", port: 8443))
        XCTAssertNil(parse("ftp://host"))
    }

    func testIPv6() {
        XCTAssertEqual(parse("fe80::1"), QuickConnectAddress(host: "fe80::1"))
        XCTAssertEqual(parse("[fe80::1]:2222"), QuickConnectAddress(host: "fe80::1", port: 2222))
        XCTAssertEqual(parse("[fe80::1]"), QuickConnectAddress(host: "fe80::1"))
        XCTAssertNil(parse("[fe80::1"))
        XCTAssertEqual(QuickConnectAddress(host: "fe80::1", port: 22).hostAndPort, "[fe80::1]:22")
    }

    func testNothingToConnectTo() {
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("   "))
        XCTAssertNil(parse("user@"))
        XCTAssertNil(parse("two words"))
    }

    func testConnection() {
        let a = parse("CORP\\admin@dc1:3390")!
        let node = a.makeConnection(protocolType: "RDP")
        XCTAssertEqual(node.name, "dc1:3390")
        XCTAssertEqual(node.hostname, "dc1")
        XCTAssertEqual(node.port, 3390)
        XCTAssertEqual(node.protocolType, "RDP")
        XCTAssertEqual(node.username, "admin")
        XCTAssertEqual(node.domain, "CORP")

        let ssh = parse("box")!.makeConnection(protocolType: "SSH2")
        XCTAssertEqual(ssh.name, "box")
        XCTAssertEqual(ssh.port, 22)
        XCTAssertEqual(ssh.icon, "SSH")
    }

    func testHistory() {
        let a = QuickConnectHistoryEntry(address: "host", protocolType: "RDP")
        let b = QuickConnectHistoryEntry(address: "host", protocolType: "SSH2")
        XCTAssertEqual(a.text, "rdp://host")
        // The text of an entry reads back as the same connection.
        XCTAssertEqual(QuickConnectAddress.parse(b.text)?.protocolType, "SSH2")

        var h = QuickConnectHistoryEntry.adding(a, to: [])
        h = QuickConnectHistoryEntry.adding(b, to: h)
        XCTAssertEqual(h, [b, a])
        h = QuickConnectHistoryEntry.adding(QuickConnectHistoryEntry(address: "HOST", protocolType: "RDP"), to: h)
        XCTAssertEqual(h.map(\.protocolType), ["RDP", "SSH2"])

        let many = (0..<30).reduce([QuickConnectHistoryEntry]()) {
            QuickConnectHistoryEntry.adding(QuickConnectHistoryEntry(address: "h\($1)", protocolType: "VNC"), to: $0)
        }
        XCTAssertEqual(many.count, 20)
        XCTAssertEqual(many.first?.address, "h29")
    }

    func testStandardPorts() {
        let ports = ["RDP": 3389, "VNC": 5900, "SSH2": 22, "Telnet": 23, "HTTP": 80, "HTTPS": 443]
        for (proto, port) in ports {
            XCTAssertEqual(QuickConnectAddress.protocolType(forPort: port), proto)
        }
        XCTAssertNil(QuickConnectAddress.protocolType(forPort: 2222))
    }

    func testProtocolToConnect() {
        let history = [QuickConnectHistoryEntry(address: "box:2222", protocolType: "SSH2"),
                       QuickConnectHistoryEntry(address: "root@web:22", protocolType: "SSH2"),
                       QuickConnectHistoryEntry(address: "web:5900", protocolType: "VNC")]
        func pick(_ s: String) -> String? {
            QuickConnectAddress.protocolToConnect(s, history: history, shown: "RDP")
        }
        // 1. A scheme wins, even over a standard port of another protocol.
        XCTAssertEqual(pick("telnet://box:22"), "Telnet")
        // 2. A standard port, even over the history.
        XCTAssertEqual(pick("web:3389"), "RDP")
        XCTAssertEqual(pick("10.0.0.5:5900"), "VNC")
        XCTAssertEqual(pick("10.0.0.5:443"), "HTTPS")
        // 3. The history: the same address, or the same host when no port is typed.
        XCTAssertEqual(pick("BOX:2222"), "SSH2")
        XCTAssertEqual(pick("web"), "VNC")
        XCTAssertEqual(pick("box"), "SSH2")
        XCTAssertEqual(pick("root@web"), "SSH2")
        // ...and failing that, the protocol shown beside the field.
        XCTAssertEqual(pick("box:2223"), "RDP")
        XCTAssertEqual(pick("other"), "RDP")
        XCTAssertNil(pick(""))
    }

    func testChoosingAProtocolFillsThePort() {
        func choose(_ s: String, _ p: String, filled: Int? = nil) -> String? {
            QuickConnectAddress.text(s, choosing: p, filledPort: filled)
        }
        XCTAssertEqual(choose("10.0.0.5", "RDP"), "10.0.0.5:3389")
        XCTAssertEqual(choose("root@box", "SSH2"), "root@box:22")
        XCTAssertEqual(choose("fe80::1", "VNC"), "[fe80::1]:5900")
        // A port written in by an earlier choice is replaced...
        XCTAssertEqual(choose("10.0.0.5:3389", "VNC", filled: 3389), "10.0.0.5:5900")
        // ...one typed is left alone.
        XCTAssertEqual(choose("10.0.0.5:3390", "VNC"), "10.0.0.5:3390")
        XCTAssertEqual(choose("10.0.0.5:3389", "VNC"), "10.0.0.5:3389")
        // The scheme goes: the button says the protocol now.
        XCTAssertEqual(choose("ssh2://root@box:2222", "SSH2"), "root@box:2222")
        XCTAssertNil(choose("", "RDP"))
    }

    func testHistoryKeepsTheOnePasswordItem() throws {
        // Entries saved before the item was kept still read.
        let old = try JSONDecoder().decode([QuickConnectHistoryEntry].self,
                                           from: Data(#"[{"address":"dc-01","protocolType":"RDP"}]"#.utf8))
        XCTAssertNil(old[0].onePassword)
        let entry = QuickConnectHistoryEntry(address: "dc-01", protocolType: "RDP", onePassword: "op://v/i")
        let back = try JSONDecoder().decode(QuickConnectHistoryEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(back.onePassword, "op://v/i")
    }
}
