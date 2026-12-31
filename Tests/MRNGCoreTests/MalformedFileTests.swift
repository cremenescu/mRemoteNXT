// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

/// Files that stopped the app, held it for minutes, or came out of a save unreadable, as
/// MutationTests first found them.
final class MalformedFileTests: XCTestCase {
    private let master = MRNGCrypto.defaultPassword

    /// A one-connection file whose secrets are sealed with `count` iterations, its
    /// KdfIterations attribute then written as `text`.
    private func file(iterations count: Int = 1000, written text: String? = nil,
                      wholeFile: Bool = false) throws -> Data {
        let connection = MRNGNode.makeConnection(name: "host", hostname: "192.0.2.30")
        connection.setAttribute("Password", try XCTUnwrap(
            MRNGCrypto.encrypt(plaintext: "Test-Pass", password: master, iterations: count)))
        let doc = ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: count,
                           fullFileEncryption: wholeFile,
                           protected: try XCTUnwrap(MRNGCrypto.makeProtected(password: master, iterations: count)),
                           confVersion: "2.6", roots: [connection])
        let xml = try XCTUnwrap(ConfConsSerializer.serialize(doc))
        guard let text else { return Data(xml.utf8) }
        let attribute = "KdfIterations=\"\(count)\""
        XCTAssertEqual(xml.components(separatedBy: attribute).count, 2)
        return Data(xml.replacingOccurrences(of: attribute, with: "KdfIterations=\"\(text)\"").utf8)
    }

    private func assertRefused(_ data: Data, showing shown: String, file: StaticString = #filePath,
                               line: UInt = #line) {
        XCTAssertThrowsError(try ConfConsParser.parse(data: data), file: file, line: line) { error in
            guard case ConfConsError.kdfIterationsOutOfRange(let value) = error else {
                return XCTFail("refused for another reason: \(error)", file: file, line: line)
            }
            XCTAssertEqual(value, shown, file: file, line: line)
        }
    }

    /// 0, a negative count and one above UInt32.max stopped the app when the file opened;
    /// two billion held it about 12 minutes. None of them is opened now.
    func testIterationCountsOutsideTheRangeAreRefused() throws {
        for value in ["0", "-1", "-0", "50001", "2000000000", "2147483648", "4294967295",
                      "4294967296", "99999999999999999999", "-99999999999999999999"] {
            assertRefused(try file(written: value), showing: value)
        }
        assertRefused(try file(written: " 0 "), showing: "0")
        // A file encrypted as a whole derives its key while it is parsed, which is where
        // these stopped the app.
        for value in ["0", "-1", "4294967296"] {
            assertRefused(try file(written: value, wholeFile: true), showing: value)
        }
    }

    /// Read as mRemoteNG reads it (.NET's int.Parse): white space around the number and a
    /// sign are allowed. Before, a count with spaces around it was read as 1,000 and no
    /// password in the file opened.
    func testIterationCountsInTheRangeOpen() throws {
        for (text, count) in [("1", 1), ("1000", 1000), ("+2500", 2500), ("007", 7), ("50000", 50000),
                              (" 4000 ", 4000), ("&#9;3000&#10;", 3000)] {
            for wholeFile in [false, true] {
                let doc = try ConfConsParser.parse(data: file(iterations: count, written: text, wholeFile: wholeFile))
                XCTAssertEqual(doc.kdfIterations, count, text)
                XCTAssertTrue(doc.acceptsMasterPassword(master), text)
                let sealed = try XCTUnwrap(doc.roots.first?.attributes["Password"])
                XCTAssertEqual(MRNGCrypto.decrypt(base64: sealed, password: master, iterations: doc.kdfIterations),
                               "Test-Pass", text)
            }
        }
    }

    /// Text that is not a number keeps the default of 1,000, as it always has.
    func testIterationTextThatIsNotANumberKeepsTheDefault() throws {
        for text in ["", "abc", "1e3", "0x10", "1.0", "1 000", "+", "-", "\u{FF11}\u{FF10}\u{FF10}\u{FF10}"] {
            let doc = try ConfConsParser.parse(data: file(written: text))
            XCTAssertEqual(doc.kdfIterations, 1000, text)
            XCTAssertTrue(doc.acceptsMasterPassword(master), text)
        }
    }

    /// Whatever asks for a key with a count outside the range gets nil or false back, never
    /// a stop: the parser is not the only way a count reaches these.
    func testCryptoRefusesIterationCountsOutsideTheRange() throws {
        let protected = try XCTUnwrap(MRNGCrypto.makeProtected(password: master, iterations: 1000))
        for count in [0, -1, 50_001, Int(UInt32.max), Int(UInt32.max) + 1, Int.max, Int.min] {
            XCTAssertNil(MRNGCrypto.pbkdf2SHA1(password: master, salt: Data(count: 16), iterations: count,
                                               keyLength: 32), "\(count)")
            XCTAssertNil(MRNGCrypto.encrypt(plaintext: "x", password: master, iterations: count), "\(count)")
            XCTAssertNil(MRNGCrypto.makeProtected(password: master, iterations: count), "\(count)")
            XCTAssertNil(MRNGCrypto.decrypt(base64: protected, password: master, iterations: count), "\(count)")
            XCTAssertFalse(MRNGCrypto.passwordIsCorrect(protectedBase64: protected, password: master,
                                                        iterations: count), "\(count)")
            XCTAssertFalse(PasswordCheck.sealed(protected: protected, iterations: count).accepts(master), "\(count)")
            let doc = ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: count,
                               fullFileEncryption: true, protected: protected, confVersion: "2.6",
                               roots: [MRNGNode.makeContainer(name: "folder")])
            XCTAssertNil(ConfConsSerializer.serialize(doc), "\(count)")
        }
        XCTAssertNotNil(MRNGCrypto.pbkdf2SHA1(password: master, salt: Data(count: 16), iterations: 1, keyLength: 32))
    }

    /// EncryptionEngine, BlockCipherMode and ConfVersion were written as they were: an & or
    /// a < made a file that would not open again, and a quote added an attribute of its own.
    func testRootAttributesSurviveASave() throws {
        let cases = [("AES & Co", "GCM", "2.6"), ("AES", "<GCM>", "2.6"), ("AES", "GCM", "2.6\" Injected=\"1"),
                     ("A\tE\nS", "GC'M", "2.8 "), ("AES", "GCM", "")]
        for (engine, mode, version) in cases {
            let doc = ConfCons(encryptionEngine: engine, blockCipherMode: mode, kdfIterations: 1000,
                               fullFileEncryption: false,
                               protected: try XCTUnwrap(MRNGCrypto.makeProtected(password: master, iterations: 1000)),
                               confVersion: version, roots: [MRNGNode.makeConnection(name: "host")])
            let saved = try XCTUnwrap(ConfConsSerializer.serialize(doc))
            let back = try ConfConsParser.parse(data: Data(saved.utf8))
            XCTAssertEqual(back.encryptionEngine, engine)
            XCTAssertEqual(back.blockCipherMode, mode)
            XCTAssertEqual(back.confVersion, version.isEmpty ? "2.6" : version)
            XCTAssertEqual(ConfConsSerializer.serialize(back), saved, "\(engine) \(mode) \(version)")
        }
    }
}

extension MalformedFileTests {
    /// A control character XML 1.0 cannot hold, saved as it was, made the whole file
    /// unreadable, and a U+FEFF came back from Apple's XMLParser in some places and not in
    /// others. Both are left out of the save; the rest of the value stays.
    func testControlCharactersDoNotBreakASave() throws {
        let connection = MRNGNode.makeConnection(name: "host\u{1}", hostname: "192.0.2.31\u{0}")
        connection.setAttribute("Username", "\u{FEFF}user\u{5}a\u{FEFF}")
        connection.setAttribute("Descr", "line\u{B}one\u{C}\u{1F} \u{FFFE}\u{FFFF}two\tthree\r\nfour \u{1F600}")
        connection.pluginData = "<x>\u{8}</x>"
        let doc = ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: 1000,
                           fullFileEncryption: false, protected: "", confVersion: "2.6", roots: [connection])
        let back = try ConfConsParser.parse(data: Data(XCTUnwrap(ConfConsSerializer.serialize(doc)).utf8))
        let node = try XCTUnwrap(back.roots.first)
        XCTAssertEqual(node.name, "host")
        XCTAssertEqual(node.attributes["Hostname"], "192.0.2.31")
        XCTAssertEqual(node.attributes["Username"], "usera")
        XCTAssertEqual(node.attributes["Descr"], "lineone two\tthree\r\nfour \u{1F600}")
        XCTAssertEqual(node.pluginData, "<x></x>")
    }

    /// The inputs MutationTests found: a username with a control character from an .rdp
    /// file and from an rdp:// link, and an address that starts with U+FEFF.
    func testImportedControlCharactersDoNotBreakASave() throws {
        let file = RDPFile.parse(data: Data("full address:s:192.0.2.20\r\nusername:s:EXAMPLE\\user.r\u{5}\n".utf8))
        let link = try XCTUnwrap(RDPFile.parse(uri: "rdp://full%20address=s:192.0.2.21&username=s:user\u{1D}u"))
        let bom = try XCTUnwrap(RDPFile.parse(uri: "rdp://full%20address=s:\u{FEFF}0dp://full%20address=s:0"))
        for settings in [file, link, bom] {
            let connection = try XCTUnwrap(RDPFile.makeConnection(name: "imported", settings: settings))
            let doc = ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: 1000,
                               fullFileEncryption: false, protected: "", confVersion: "2.6", roots: [connection])
            let saved = try XCTUnwrap(ConfConsSerializer.serialize(doc))
            let back = try ConfConsParser.parse(data: Data(saved.utf8))
            XCTAssertEqual(ConfConsSerializer.serialize(back), saved)
        }
    }
}
