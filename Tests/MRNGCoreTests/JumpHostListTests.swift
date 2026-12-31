// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class JumpHostListTests: XCTestCase {
    private var roots: [MRNGNode] = []
    private var nodes: [String: MRNGNode] = [:]

    override func setUp() {
        roots = []
        nodes = [:]
    }

    private func folder(_ name: String, in parent: String? = nil) {
        place(MRNGNode(id: name, name: name, isContainer: true, attributes: [:]), in: parent)
    }

    private func connection(_ name: String, _ address: String = "", in parent: String? = nil,
                            through host: String? = nil, protocolType: String = "SSH2") {
        var attributes = ["Protocol": protocolType, "Hostname": address]
        attributes[MRNGNode.jumpConnectionAttribute] = host
        place(MRNGNode(id: name, name: name, isContainer: false, attributes: attributes), in: parent)
    }

    private func place(_ node: MRNGNode, in parent: String?) {
        nodes[node.id] = node
        if let parent { nodes[parent]!.addChild(node) } else { roots.append(node) }
    }

    private func list(for name: String) -> JumpHostList {
        let document = ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: 1000,
                                fullFileEncryption: false, protected: "", confVersion: "2.6", roots: roots)
        return JumpHostList(for: nodes[name]!, in: document, direct: "Direct connection")
    }

    /// The rows as text: a folder with a slash, what is inside folders two spaces further in for
    /// each of them, the marked row with a > in front and the chosen one with a tick behind.
    private func drawn(_ list: JumpHostList) -> [String] {
        list.rows.enumerated().map { index, row in
            let text = switch row {
            case .direct: "direct"
            case .used: "USED"
            case .all: "ALL"
            case .folder(let node, let depth): String(repeating: "  ", count: depth) + node.name + "/"
            case .host(let node, let depth): String(repeating: "  ", count: depth ?? 0) + node.name
            }
            return (index == list.marked ? ">" : "") + text + (list.isChosen(row) ? " ✓" : "")
        }
    }

    private func found(_ text: String, _ list: JumpHostList) -> [String] {
        var list = list
        list.type(text)
        return drawn(list)
    }

    /// Two sites with a jump host each, one of them used more, a server outside any folder and
    /// a folder without SSH.
    private func sites() {
        folder("North"); folder("Servers", in: "North"); folder("South"); folder("Windows")
        connection("web-10", "10.1.0.10", in: "Servers", through: "gate-north")
        connection("web-9", "10.1.0.9", in: "Servers", through: "gate-north")
        connection("gate-north", "10.1.0.1", in: "North")
        connection("db", "db.south.example.com", in: "South", through: "gate-south")
        connection("gate-south", "10.2.0.1", in: "South", protocolType: "SSH1")
        connection("desktop", "10.3.0.5", in: "Windows", protocolType: "RDP")
        connection("spare", "192.0.2.7")
    }

    func testUsedOnesThenEveryFolder() {
        sites()
        // The folders keep the order of the file, where web-10 is before web-9.
        XCTAssertEqual(drawn(list(for: "spare")), [
            ">direct ✓", "USED", "gate-north", "gate-south", "ALL",
            "North/", "  Servers/", "    web-10", "    web-9", "  gate-north",
            "South/", "  db", "  gate-south",
        ])
    }

    func testOpensOnTheChosenOne() {
        sites()
        XCTAssertEqual(drawn(list(for: "db")), [
            "direct", "USED", "gate-north", ">gate-south ✓", "ALL",
            "North/", "  Servers/", "    web-10", "    web-9", "  gate-north",
            "South/", "  gate-south ✓", "spare",
        ])
    }

    func testNoneUsedHasNoHeadings() {
        folder("Lab")
        connection("a", in: "Lab"); connection("b", in: "Lab"); connection("c")
        XCTAssertEqual(drawn(list(for: "a")), [">direct ✓", "Lab/", "  b", "c"])
        roots = []; nodes = [:]
        connection("alone")
        XCTAssertEqual(drawn(list(for: "alone")), [">direct ✓"])
    }

    /// Equally used ones go by their names, with the numbers in them read as numbers.
    func testOrderOfTheUsedOnes() {
        for name in ["gate-10", "gate-2", "main", "new"] { connection(name) }
        connection("a", through: "gate-10"); connection("b", through: "gate-2")
        connection("c", through: "main"); connection("d", through: "main")
        // Not counted: only an SSH connection goes through a jump host.
        connection("e", through: "gate-10", protocolType: "RDP")
        XCTAssertEqual(drawn(list(for: "new")).prefix(6), [">direct ✓", "USED", "main", "gate-2", "gate-10", "ALL"])
    }

    /// A connection reached through this one, at any distance, would close a loop.
    func testNoLoops() {
        connection("a"); connection("b", through: "a"); connection("c", through: "b"); connection("d")
        XCTAssertEqual(drawn(list(for: "a")), [">direct ✓", "d"])
        XCTAssertEqual(drawn(list(for: "b")), ["direct", "USED", ">a ✓", "ALL", "a ✓", "d"])
        // Two that name each other, which a file can have.
        nodes["a"]!.setAttribute(MRNGNode.jumpConnectionAttribute, "b")
        XCTAssertEqual(drawn(list(for: "a")), [">direct", "d"])
    }

    func testChosenOneThatIsGone() {
        connection("a", through: "deleted"); connection("b")
        XCTAssertEqual(drawn(list(for: "a")), [">direct ✓", "b"])
        // Still there, but no longer SSH: the route goes through it, so it is not direct.
        connection("c", through: "web"); connection("web", protocolType: "HTTP")
        XCTAssertEqual(drawn(list(for: "c")), [">direct", "a", "b"])
    }

    func testFindsByNameAddressAndFolder() {
        sites()
        let list = list(for: "spare")
        XCTAssertEqual(found("web", list), [">web-9", "web-10"])
        XCTAssertEqual(found("10.2", list), [">gate-south"])
        XCTAssertEqual(found("servers", list), [">web-9", "web-10"])
        // In the name first, then the ones that are only in a folder of that name.
        XCTAssertEqual(found("north", list), [">gate-north", "web-9", "web-10"])
        XCTAssertEqual(found("spare", list), [])
        XCTAssertEqual(found("desktop", list), [])
    }

    func testEveryWordInAnyOrder() {
        sites()
        let list = list(for: "spare")
        XCTAssertEqual(found("north web", list), [">web-9", "web-10"])
        XCTAssertEqual(found("  10.1   NORTH  servers 9 ", list), [">web-9"])
        XCTAssertEqual(found("web south", list), [])
        // As the editor shows one: name — address.
        XCTAssertEqual(found("gate-south — 10.2.0.1", list), [">gate-south"])
    }

    func testCaseAndAccents() {
        folder("București")
        connection("Łódź-1", in: "București"); connection("ISTANBUL"); connection("Straße"); connection("a")
        let list = list(for: "a")
        XCTAssertEqual(found("lodz", list), [">Łódź-1"])
        XCTAssertEqual(found("ŁÓDŹ", list), [">Łódź-1"])
        XCTAssertEqual(found("bucuresti", list), [">Łódź-1"])
        XCTAssertEqual(found("istanbul", list), [">ISTANBUL"])
        XCTAssertEqual(found("strasse", list), [">Straße"])
    }

    func testDirectIsFoundToo() {
        sites()
        connection("direct-line", in: "South")
        XCTAssertEqual(found("dir", list(for: "spare")), [">direct ✓", "direct-line"])
        XCTAssertEqual(found("connection", list(for: "db")), [">direct"])
    }

    func testEmptyFieldBringsTheListBack() {
        sites()
        var list = list(for: "db")
        let before = drawn(list)
        list.type("nothing like it")
        XCTAssertEqual(list.rows, [])
        XCTAssertNil(list.marked)
        list.move(1)
        XCTAssertNil(list.marked)
        for text in ["", "   ", "—"] {
            list.type("web")
            list.type(text)
            XCTAssertEqual(drawn(list), before)
        }
    }

    /// The arrows skip the headings and the folders, and stop at both ends.
    func testMoving() {
        sites()
        var list = list(for: "spare")
        var seen: [String] = []
        for _ in 0..<12 {
            seen.append(drawn(list)[list.marked!].trimmingCharacters(in: CharacterSet(charactersIn: " >✓")))
            list.move(1)
        }
        XCTAssertEqual(seen, ["direct", "gate-north", "gate-south", "web-10", "web-9", "gate-north", "db",
                              "gate-south", "gate-south", "gate-south", "gate-south", "gate-south"])
        for _ in 0..<20 { list.move(-1) }
        XCTAssertEqual(list.marked, 0)
    }

    func testFolders() {
        sites()
        XCTAssertEqual(JumpHostList.folders(of: nodes["web-9"]!), "North › Servers")
        XCTAssertEqual(JumpHostList.folders(of: nodes["spare"]!), "")
    }

    /// Thousands of connections, most of them through a jump host: opening the list and every
    /// letter typed have to go unnoticed.
    func testManyConnections() {
        for site in 0..<40 {
            folder("Site \(site)")
            connection("gate-\(site)", "10.\(site).0.1", in: "Site \(site)")
            for n in 0..<100 { connection("srv-\(site)-\(n)", "10.\(site).1.\(n)", in: "Site \(site)", through: "gate-\(site)") }
        }
        connection("new")
        var list: JumpHostList!
        let took = ContinuousClock().measure {
            list = self.list(for: "new")
            for text in ["s", "sr", "srv", "srv-3", "srv-39", "srv-39 1.7"] { list.type(text) }
        }
        XCTAssertEqual(list.rows.count, 11)
        XCTAssertLessThan(took, .seconds(3))
    }
}
