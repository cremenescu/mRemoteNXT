// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class SettingsFileTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private typealias E = SettingsFile.Element
    private typealias A = SettingsFile.Attribute

    private let sample: [SettingsFile.Element] = [
        E("General", [A("Language", "ro"), A("RestoreWindows", "true")]),
        E("Terminal", [A("FontSize", "12"), A("Theme", "macOS Light")]),
        E("ExternalTools", children: [
            E("Tool", [A("Name", "Ping"), A("CommandLine", "ping -c 5 %Host%")]),
            E("Tool", [A("Name", "Odd \"one\" & <more>"), A("CommandLine", "a\tb\nc\rd ă \u{1F600}")]),
        ]),
        E("QuickConnect", [A("Protocol", "SSH2")]),
    ]

    // MARK: - Format

    func testTheTextIsWhatTheFileLooksLike() {
        let saved = Date(timeIntervalSince1970: 1_765_528_867)
        let xml = SettingsFile.xml(Array(sample.prefix(2)), app: "0.10.0 (123)", saved: saved)
        let lines = xml.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], #"<?xml version="1.0" encoding="utf-8"?>"#)
        XCTAssertEqual(lines[1], #"<mRemoteNXTSettings ConfVersion="1.0" App="0.10.0 (123)" Saved="\#(SettingsFile.timestamp(saved))">"#)
        XCTAssertEqual(lines[2], #"  <General Language="ro" RestoreWindows="true" />"#)
        XCTAssertEqual(lines[3], #"  <Terminal FontSize="12" Theme="macOS Light" />"#)
        XCTAssertEqual(lines[4], "</mRemoteNXTSettings>")
    }

    func testWithoutVersionAndTimeTheRootSaysOnlyTheFormat() {
        let xml = SettingsFile.xml([], app: nil, saved: nil)
        XCTAssertTrue(xml.contains(#"<mRemoteNXTSettings ConfVersion="1.0">"#), xml)
    }

    func testWhatIsWrittenReadsBackTheSame() throws {
        let saved = Date(timeIntervalSince1970: 1_765_528_867)
        let xml = SettingsFile.xml(sample, app: "0.10.0 (123)", saved: saved)
        let doc = try SettingsFile.read(Data(xml.utf8))
        XCTAssertEqual(doc.formatVersion, "1.0")
        XCTAssertEqual(doc.app, "0.10.0 (123)")
        XCTAssertEqual(doc.saved, saved)
        XCTAssertEqual(doc.elements.map(\.name), ["General", "Terminal", "ExternalTools", "QuickConnect"])
        XCTAssertEqual(doc.elements[0].value("Language"), "ro")
        XCTAssertEqual(doc.elements[1].value("Theme"), "macOS Light")
        let tools = doc.elements[2].children
        XCTAssertEqual(tools.map { $0.value("Name") }, ["Ping", "Odd \"one\" & <more>"])
        // Tabs and line breaks survive as character references, which a parser does not
        // fold into spaces the way it does bare ones.
        XCTAssertEqual(tools[1].value("CommandLine"), "a\tb\nc\rd ă \u{1F600}")
        XCTAssertTrue(doc.elements[3].children.isEmpty)
    }

    func testAnEmptyListStaysAListWithNothingInIt() throws {
        let xml = SettingsFile.xml([E("ExternalTools")], app: nil, saved: nil)
        XCTAssertTrue(xml.contains("  <ExternalTools />\n"))
        let doc = try SettingsFile.read(Data(xml.utf8))
        XCTAssertEqual(doc.elements, [E("ExternalTools")])
    }

    func testControlCharactersXMLCannotHoldAreDropped() throws {
        let xml = SettingsFile.xml([E("Tool", [A("CommandLine", "a\u{1}b\u{1B}c")])], app: nil, saved: nil)
        let doc = try SettingsFile.read(Data(xml.utf8))
        XCTAssertEqual(doc.elements.first?.value("CommandLine"), "abc")
    }

    func testAConfigurationFileIsNotTakenForSettings() {
        let confCons = #"<?xml version="1.0" encoding="utf-8"?><mrng:Connections xmlns:mrng="http://mremoteng.org" Name="Connections"><Node Name="a" /></mrng:Connections>"#
        XCTAssertThrowsError(try SettingsFile.read(Data(confCons.utf8))) { error in
            XCTAssertEqual(error as? SettingsFile.ReadError, .notSettings(root: "mrng:Connections"))
        }
    }

    func testBrokenXMLIsRefused() {
        for text in ["", "not xml", #"<mRemoteNXTSettings ConfVersion="1.0"><General"#] {
            XCTAssertThrowsError(try SettingsFile.read(Data(text.utf8)), text) { error in
                guard case .unreadable = error as? SettingsFile.ReadError else {
                    return XCTFail("\(text): \(error)")
                }
            }
        }
    }

    func testAttributesReadBackInTheSameOrderEveryTime() throws {
        let xml = #"<mRemoteNXTSettings><Keyboard Zeta="1" Alpha="2" Mid="3" /></mRemoteNXTSettings>"#
        let doc = try SettingsFile.read(Data(xml.utf8))
        XCTAssertEqual(doc.elements.first?.attributes.map(\.name), ["Alpha", "Mid", "Zeta"])
        XCTAssertNil(doc.app)
        XCTAssertNil(doc.saved)
    }

    // MARK: - Backups

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func testABackupIsACopyNamedAfterTheFileAndTheTime() throws {
        let file = dir.appendingPathComponent("confSettings.xml")
        try Data("one".utf8).write(to: file)
        let when = Date(timeIntervalSince1970: 1_765_528_867)
        FileBackups.backUp(file, keep: 10, now: when)
        let copy = FileBackups.copyURL(for: file, at: when)
        XCTAssertEqual(copy.deletingLastPathComponent().lastPathComponent, "backups")
        XCTAssertTrue(copy.lastPathComponent.hasPrefix("confSettings-"))
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "one")
    }

    func testTwoCopiesInTheSameSecondBothStay() throws {
        let file = dir.appendingPathComponent("confSettings.xml")
        let when = Date(timeIntervalSince1970: 1_765_528_867)
        FileBackups.store(Data("before the import".utf8), asCopyOf: file, keep: 10, now: when)
        try Data("imported".utf8).write(to: file)
        FileBackups.backUp(file, keep: 10, now: when)
        let first = FileBackups.copyURL(for: file, at: when)
        let second = FileBackups.copyURL(for: file, at: when.addingTimeInterval(1))
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "before the import")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "imported")
    }

    func testNoCopyOfAFileThatIsNotThereAndNoneWithTheCountAtZero() throws {
        let file = dir.appendingPathComponent("confSettings.xml")
        FileBackups.backUp(file, keep: 10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("backups").path))
        try Data("one".utf8).write(to: file)
        FileBackups.backUp(file, keep: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("backups").path))
    }

    /// The settings file sitting next to confCons.xml shares its backups folder: each keeps
    /// its own number of copies and never touches the other's, nor anything else there.
    func testEachFileRotatesOnlyItsOwnCopies() throws {
        let settings = dir.appendingPathComponent("confSettings.xml")
        let conf = dir.appendingPathComponent("confCons.xml")
        try Data("s".utf8).write(to: settings)
        try Data("c".utf8).write(to: conf)
        let start = Date(timeIntervalSince1970: 1_765_528_867)
        for i in 0..<5 {
            FileBackups.backUp(conf, keep: 10, now: start.addingTimeInterval(Double(i)))
        }
        let backups = dir.appendingPathComponent("backups")
        try Data("mine".utf8).write(to: backups.appendingPathComponent("notes.txt"))
        for i in 0..<5 {
            FileBackups.backUp(settings, keep: 3, now: start.addingTimeInterval(Double(10 + i)))
        }
        let all = names(in: backups)
        XCTAssertEqual(all.filter { $0.hasPrefix("confCons-") }.count, 5)
        let mine = all.filter { $0.hasPrefix("confSettings-") }
        XCTAssertEqual(mine, [12, 13, 14].map { FileBackups.copyURL(for: settings, at: start.addingTimeInterval(Double($0))).lastPathComponent })
        XCTAssertTrue(all.contains("notes.txt"))
    }

    func testTheSettingsInUseCanBeKeptAmongTheCopiesOfAFile() throws {
        let file = dir.appendingPathComponent("confSettings.xml")
        let when = Date(timeIntervalSince1970: 1_765_528_867)
        FileBackups.store(Data("now".utf8), asCopyOf: file, keep: 10, now: when)
        XCTAssertEqual(try String(contentsOf: FileBackups.copyURL(for: file, at: when), encoding: .utf8), "now")
        // The file itself is not created by it.
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - Every setting is in the file

    private var repo: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The text between BEGIN and END settings-file coverage in App/SettingsFile.swift.
    private func coverageBlock() throws -> String {
        let table = try String(contentsOf: repo.appendingPathComponent("App/SettingsFile.swift"), encoding: .utf8)
        let begin = try XCTUnwrap(table.range(of: "// BEGIN settings-file coverage"))
        let end = try XCTUnwrap(table.range(of: "// END settings-file coverage"))
        return String(table[begin.upperBound..<end.lowerBound])
    }

    /// The list a declaration in the block is set to, from "= [" to its closing bracket.
    private func list(_ declaration: String, in block: String) throws -> String {
        let start = try XCTUnwrap(block.range(of: declaration), "\(declaration) not in the coverage block")
        let open = try XCTUnwrap(block.range(of: "= [", range: start.upperBound..<block.endIndex))
        let close = try XCTUnwrap(block.range(of: "]", range: open.upperBound..<block.endIndex))
        return String(block[open.upperBound..<close.lowerBound])
    }

    /// Every @Published setting in App/Preferences.swift is either in the settings file's
    /// table (App/SettingsFile.swift, a key path between the coverage markers) or left out of
    /// it by name on purpose. A setting added later fails here until it is one or the other,
    /// so the file can never quietly miss one.
    func testEveryPreferenceIsInTheSettingsFileOrLeftOutOnPurpose() throws {
        let preferences = try String(contentsOf: repo.appendingPathComponent("App/Preferences.swift"), encoding: .utf8)
        let settings = matches(#"@Published\s+(?:private\(set\)\s+)?var\s+(\w+)"#, in: preferences)
        XCTAssertGreaterThan(settings.count, 30, "Preferences.swift not read as expected")

        let block = try coverageBlock()
        let inFile = matches(#"\\\.(\w+)"#, in: block)
        let leftOut = matches(#""(\w+)""#, in: try list("static let leftOut", in: block))

        let missing = settings.subtracting(inFile).subtracting(leftOut)
        XCTAssertTrue(missing.isEmpty, """
            Not in the settings file: \(missing.sorted()). Add each one to SettingsFileTable.entries \
            in App/SettingsFile.swift, or to its leftOut list if it belongs to this Mac only.
            """)
        XCTAssertTrue(inFile.isDisjoint(with: leftOut), "Both in the file and left out: \(inFile.intersection(leftOut).sorted())")
        XCTAssertTrue(leftOut.isSubset(of: settings), "Left out but not in Preferences: \(leftOut.subtracting(settings).sorted())")
    }

    /// The pages of Settings may show only what the settings file holds or names as left out:
    /// a setting of Preferences (the test above), or something kept by a type listed in
    /// SettingsFileTable.stores. Read from the source of SettingsView.swift and of the views it
    /// shows from other files, as far as they lead.
    func testEverySettingsPageShowsOnlyWhatTheSettingsFileCovers() throws {
        let source = try settingsPagesSource()
        XCTAssertTrue(source.contains("ConnectionsFolderRow"), "the views Settings shows were not followed")
        let block = try coverageBlock()
        let stores = matches(#""(\w+)":"#, in: try list("static let stores", in: block))

        XCTAssertFalse(source.contains("@AppStorage"), """
            A page of Settings keeps a value with @AppStorage, outside Preferences: make it a setting \
            of Preferences, which the settings file covers.
            """)
        XCTAssertTrue(matches(#"(UserDefaults\s*(?:\.standard|\())"#, in: source).isEmpty, """
            A page of Settings reads or writes UserDefaults itself: make it a setting of Preferences, \
            which the settings file covers.
            """)

        // The types the pages get things from: singletons (KnownServers has one for each
        // protocol) and environment objects.
        var used = matches(#"\b([A-Z]\w*)\.(?:shared|vnc|rdp)\b"#, in: source)
            .union(matches(#"@EnvironmentObject\s+(?:\w+\s+)*var\s+\w+\s*:\s*(\w+)"#, in: source))
        used = used.filter { !$0.hasPrefix("NS") && $0 != "Preferences" }
        XCTAssertTrue(used.isSubset(of: stores), """
            The pages of Settings use \(used.subtracting(stores).sorted()), which the settings file does \
            not cover: put what it keeps in the file (SettingsFileTable in App/SettingsFile.swift), or \
            name the type in SettingsFileTable.stores with the reason it is left out.
            """)
        XCTAssertTrue(stores.isSubset(of: used), "In SettingsFileTable.stores but no page uses it: \(stores.subtracting(used).sorted())")

        // What the controls are bound to: $root.property, where root is one of these stores,
        // Preferences, or an element of a list of Preferences that is in the file.
        let inFile = matches(#"\\\.(\w+)"#, in: block)
        var roots = Set(pairs(#"var\s+(\w+)\s*=\s*(?:\w+\.)*(\w+)\.shared\b"#, in: source)
            .filter { $0.1 == "Preferences" || stores.contains($0.1) }.map(\.0))
        roots.formUnion(pairs(#"@EnvironmentObject\s+(?:\w+\s+)*var\s+(\w+)\s*:\s*(\w+)"#, in: source)
            .filter { stores.contains($0.1) }.map(\.0))
        roots.formUnion(pairs(#"ForEach\(\$\w+\.(\w+)\)\s*\{\s*\$(\w+)\s+in"#, in: source)
            .filter { inFile.contains($0.0) }.map(\.1))
        let bound = matches(#"\$([A-Za-z_]\w*)\.\w+"#, in: source)
        XCTAssertTrue(bound.isSubset(of: roots), """
            Controls in Settings are bound to \(bound.subtracting(roots).sorted().map { "$" + $0 }), \
            which the settings file does not cover: bind them to a setting of Preferences, or name the \
            type that keeps them in SettingsFileTable.stores.
            """)
    }

    /// SettingsView.swift, and the declarations of the views from App it shows, followed from
    /// view to view.
    private func settingsPagesSource() throws -> String {
        let app = repo.appendingPathComponent("App")
        var views: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: app.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)
            for chunk in declarations(in: text) {
                if let view = matches(#"^(?:(?:private|fileprivate)\s+)?struct\s+(\w+)\s*:\s*View\b"#, in: chunk).first {
                    views[view] = chunk
                }
            }
        }
        var source = try String(contentsOf: app.appendingPathComponent("SettingsView.swift"), encoding: .utf8)
        var seen: Set<String> = ["SettingsView"]
        var queue = [source]
        while let text = queue.popLast() {
            for name in matches(#"\b([A-Z]\w*)\s*\("#, in: text) where !seen.contains(name) {
                guard let chunk = views[name] else { continue }
                seen.insert(name)
                source += "\n" + chunk
                queue.append(chunk)
            }
        }
        return source
    }

    /// A file cut where a type or an extension starts at the beginning of a line.
    private func declarations(in text: String) -> [String] {
        let start = try! NSRegularExpression(
            pattern: #"^(?:(?:private|fileprivate|public|internal)\s+)?(?:final\s+)?(?:struct|class|enum|extension|protocol|actor)\s"#)
        var chunks: [String] = []
        var current = ""
        for line in text.components(separatedBy: "\n") {
            if start.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            current += line + "\n"
        }
        chunks.append(current)
        return chunks
    }

    private func matches(_ pattern: String, in text: String) -> Set<String> {
        let re = try! NSRegularExpression(pattern: pattern)
        return Set(re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        })
    }

    /// The first two groups of every match.
    private func pairs(_ pattern: String, in text: String) -> [(String, String)] {
        let re = try! NSRegularExpression(pattern: pattern)
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let a = Range(m.range(at: 1), in: text), let b = Range(m.range(at: 2), in: text) else { return nil }
            return (String(text[a]), String(text[b]))
        }
    }
}
