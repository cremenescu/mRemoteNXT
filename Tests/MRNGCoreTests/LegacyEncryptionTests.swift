// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
import CryptoKit
import CommonCrypto
@testable import MRNGCore

/// mRemoteNG 1.75's LegacyRijndaelCryptographyProvider.Encrypt, only to build fixtures. The
/// decrypting side is held to vectors from mRemoteNG's own tests and from openssl instead.
private func legacyEncrypt(_ plain: String, _ password: String) -> String {
    let key = Data(Insecure.MD5.hash(data: Data(password.utf8)))
    let iv = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    let input = Data(plain.utf8)
    var out = Data(count: input.count + kCCBlockSizeAES128)
    let capacity = out.count
    var moved = 0
    let status = out.withUnsafeMutableBytes { o in
        input.withUnsafeBytes { i in
            iv.withUnsafeBytes { v in
                key.withUnsafeBytes { k in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, v.baseAddress, i.baseAddress, input.count,
                            o.baseAddress, capacity, &moved)
                }
            }
        }
    }
    precondition(status == kCCSuccess)
    return (iv + out.prefix(moved)).base64EncodedString()
}

final class LegacyEncryptionTests: XCTestCase {
    private let password = "Parol\u{0103}-\u{0162}!"
    private let unicodeSecret = "\u{0218}oseaua 42 \u{2013} \u{00FC}"

    /// The vector in mRemoteNG's LegacyRijndaelCryptographyProviderTests.
    func testDecryptsMRemoteNGsOwnVector() {
        let vector = "RmV7zw/a7ZRRzZdcTkrLDgBfyEmeh8OFMgg2OKFJnwg="
        XCTAssertEqual(MRNGCrypto.legacyDecrypt(base64: vector, password: "mR3m"), "MySecret!")
        XCTAssertNil(MRNGCrypto.legacyDecrypt(base64: vector, password: "wrongKey"))
    }

    /// Made with openssl enc -aes-128-cbc, the key the MD5 of the password's UTF-8 bytes and
    /// the IV in front, from the exact UTF-8 bytes of the strings above.
    func testDecryptsOpenSSLVectors() {
        XCTAssertEqual(MRNGCrypto.legacyDecrypt(base64: "zcsxfKQzfCJud+vvXNo7vzM+JFu2VFyq82EufMJv9WU=",
                                                password: password), "ThisIsProtected")
        XCTAssertEqual(MRNGCrypto.legacyDecrypt(base64: "fjI6+C7sZkWffeYcX3zLHwN/J1GBFoShlQoqyXY9Z5PNRMbHU5OxkxuSOKsKQYiq",
                                                password: password), unicodeSecret)
        XCTAssertEqual(MRNGCrypto.legacyDecrypt(
            base64: "/jyFhzeCH2+/Sggce29s+wIcvxJxD6wrzCAhl4K3LJA5ChB+DAdYfzGLPscSadJMFfN1wRF7K8lL1VuN7BnKAg==",
            password: "mR3m"), "a password that spans three AES blocks!!")
    }

    func testMalformedBlobs() {
        XCTAssertNil(MRNGCrypto.legacyDecrypt(base64: "", password: "mR3m"))
        XCTAssertNil(MRNGCrypto.legacyDecrypt(base64: "not base64 at all", password: "mR3m"))
        XCTAssertNil(MRNGCrypto.legacyDecrypt(base64: Data(count: 16).base64EncodedString(), password: "mR3m"))
        XCTAssertNil(MRNGCrypto.legacyDecrypt(base64: Data(count: 40).base64EncodedString(), password: "mR3m"))
    }

    func testPasswordCheckNeedsTheWholeMarker() {
        let protected = "zcsxfKQzfCJud+vvXNo7vzM+JFu2VFyq82EufMJv9WU="
        XCTAssertTrue(MRNGCrypto.legacyPasswordIsCorrect(protectedBase64: protected, password: password))
        XCTAssertFalse(MRNGCrypto.legacyPasswordIsCorrect(protectedBase64: protected, password: "mR3m"))
        // A value that decrypts but is not a marker proves nothing about the password.
        XCTAssertFalse(MRNGCrypto.legacyPasswordIsCorrect(protectedBase64: "RmV7zw/a7ZRRzZdcTkrLDgBfyEmeh8OFMgg2OKFJnwg=",
                                                          password: "mR3m"))
    }

    func testWhichFilesAreLegacy() {
        func doc(_ version: String) -> ConfCons {
            ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: 1000,
                     fullFileEncryption: false, protected: "", confVersion: version, roots: [])
        }
        for v in ["2.5", "2,5", "1.3", "0.2", "", " "] { XCTAssertTrue(doc(v).usesLegacyEncryption, v) }
        for v in ["2.6", "2,6", "2.7", "2.8", "2.9", "x"] { XCTAssertFalse(doc(v).usesLegacyEncryption, v) }
    }

    func testXMLIsNotTakenForALegacyBlob() {
        XCTAssertNil(ConfConsParser.legacyFileBlob(Data("<?xml version=\"1.0\"?><Connections/>".utf8)))
        XCTAssertNil(ConfConsParser.legacyFileBlob(Data("\u{FEFF}\n  <Connections/>".utf8)))
        XCTAssertNil(ConfConsParser.legacyFileBlob("<Connections/>".data(using: .utf16)!))
        XCTAssertNil(ConfConsParser.legacyFileBlob(Data("garbage, not base64".utf8)))
        XCTAssertEqual(ConfConsParser.legacyFileBlob(Data("QUJD\r\n".utf8)), "QUJD")
    }

    /// A file as mRemoteNG 1.75 writes it, opened with its master password and moved to the
    /// current scheme, then saved and read back as mRemoteNG 1.76 or later reads it.
    func testUpgradesAFileFrom175() throws {
        let gateway = legacyEncrypt("gw-secret", password)
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <Connections Name="Connections" Export="False" Protected="zcsxfKQzfCJud+vvXNo7vzM+JFu2VFyq82EufMJv9WU=" ConfVersion="2.5">
            <Node Name="dc-01" Type="Connection" Descr="" Icon="mRemoteNG" Panel="General" Username="admin" Domain="" Password="fjI6+C7sZkWffeYcX3zLHwN/J1GBFoShlQoqyXY9Z5PNRMbHU5OxkxuSOKsKQYiq" Hostname="10.0.0.1" Protocol="RDP" RDGatewayPassword="\(gateway)" VNCProxyPassword=" " RDGatewayAccessToken="not-a-legacy-blob" InheritPassword="False" />
        </Connections>
        """
        var doc = try ConfConsParser.parse(data: Data(xml.utf8))
        XCTAssertTrue(doc.usesLegacyEncryption)
        XCTAssertTrue(doc.acceptsMasterPassword(password))
        XCTAssertFalse(doc.acceptsMasterPassword(MRNGCrypto.defaultPassword))

        let unreadable = try XCTUnwrap(doc.upgradeLegacyEncryption(password: password))
        XCTAssertEqual(unreadable.map(\.attribute), ["RDGatewayAccessToken"])
        XCTAssertFalse(doc.usesLegacyEncryption)
        XCTAssertEqual(doc.confVersion, "2.6")
        XCTAssertEqual(doc.kdfIterations, 1000)
        XCTAssertTrue(doc.acceptsMasterPassword(password))
        XCTAssertEqual(MRNGCrypto.decrypt(base64: doc.protected, password: password, iterations: 1000),
                       MRNGCrypto.protectedMarker)

        let saved = try XCTUnwrap(ConfConsSerializer.serialize(doc, password: password))
        XCTAssertTrue(saved.contains("ConfVersion=\"2.6\""))
        let back = try XCTUnwrap(try ConfConsParser.parse(data: Data(saved.utf8), password: password).roots.first)
        func open(_ key: String) -> String? {
            MRNGCrypto.decrypt(base64: back.attributes[key] ?? "", password: password, iterations: 1000)
        }
        XCTAssertEqual(open("Password"), unicodeSecret)
        XCTAssertEqual(open("RDGatewayPassword"), "gw-secret")
        XCTAssertEqual(open("VNCProxyPassword"), " ")
        XCTAssertEqual(back.attributes["RDGatewayAccessToken"], "")
        XCTAssertEqual(back.attributes["Username"], "admin")
    }

    /// The default passphrase: the file opens without asking and says it is not protected.
    func testUpgradeWithTheDefaultPassphrase() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <Connections Name="Connections" Export="False" Protected="\(legacyEncrypt("ThisIsNotProtected", "mR3m"))" ConfVersion="2.5"><Node Name="a" Type="Connection" Password="\(legacyEncrypt("p", "mR3m"))" Hostname="h" Protocol="SSH2" /></Connections>
        """
        var doc = try ConfConsParser.parse(data: Data(xml.utf8))
        XCTAssertTrue(doc.acceptsMasterPassword(MRNGCrypto.defaultPassword))
        XCTAssertEqual(try XCTUnwrap(doc.upgradeLegacyEncryption(password: MRNGCrypto.defaultPassword)).count, 0)
        XCTAssertEqual(MRNGCrypto.decrypt(base64: doc.protected, password: MRNGCrypto.defaultPassword, iterations: 1000),
                       MRNGCrypto.unprotectedMarker)
        XCTAssertEqual(MRNGCrypto.decrypt(base64: doc.roots[0].attributes["Password"] ?? "",
                                          password: MRNGCrypto.defaultPassword, iterations: 1000), "p")
    }

    /// mRemoteNG 1.75 told to encrypt the complete file: no XML on disk, one blob.
    func testOpensAWholeFileEncryptedBy175() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <Connections Name="Connections" Export="False" Protected="\(legacyEncrypt("ThisIsProtected", password))" ConfVersion="2.5"><Node Name="web" Type="Connection" Password="\(legacyEncrypt("p1", password))" Hostname="h" Protocol="SSH2" /></Connections>
        """
        let data = Data((legacyEncrypt(xml, password) + "\r\n").utf8)

        XCTAssertThrowsError(try ConfConsParser.parse(data: data)) { error in
            guard case ConfConsError.passwordRequired(let check) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(check.accepts(self.password))
            XCTAssertFalse(check.accepts(MRNGCrypto.defaultPassword))
        }
        var doc = try ConfConsParser.parse(data: data, password: password)
        XCTAssertTrue(doc.fullFileEncryption)
        XCTAssertTrue(doc.acceptsMasterPassword(password))
        XCTAssertNotNil(doc.upgradeLegacyEncryption(password: password))

        let saved = try XCTUnwrap(ConfConsSerializer.serialize(doc, password: password))
        XCTAssertTrue(saved.contains("FullFileEncryption=\"true\""))
        XCTAssertFalse(saved.contains("Name=\"web\""), "the nodes belong inside the encrypted blob")
        let back = try XCTUnwrap(try ConfConsParser.parse(data: Data(saved.utf8), password: password).roots.first)
        XCTAssertEqual(back.name, "web")
        XCTAssertEqual(MRNGCrypto.decrypt(base64: back.attributes["Password"] ?? "", password: password,
                                          iterations: 1000), "p1")
    }
}

/// A new master password has to take every secret the file keeps.
final class ResealSecretsTests: XCTestCase {
    private let secrets = [("Password", "p"), ("RDGatewayPassword", "g"), ("VNCProxyPassword", "v"),
                           ("RDGatewayAccessToken", "t")]

    private func document(_ node: MRNGNode) -> ConfCons {
        ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: 1000,
                 fullFileEncryption: false, protected: "", confVersion: "2.6", roots: [node])
    }

    private func seal(_ value: String, _ password: String) throws -> String {
        try XCTUnwrap(MRNGCrypto.encrypt(plaintext: value, password: password, iterations: 1000))
    }

    func testEverySecretMovesToTheNewPassword() throws {
        let node = MRNGNode.makeConnection(name: "rdp")
        for (key, value) in secrets { node.attributes[key] = try seal(value, "old") }
        let plan = try XCTUnwrap(document(node).resealSecrets(
            open: { MRNGCrypto.decrypt(base64: $0, password: "old", iterations: 1000) },
            newPassword: "new", iterations: 1000))
        XCTAssertTrue(plan.unreadable.isEmpty)
        plan.apply()
        for (key, value) in secrets {
            XCTAssertEqual(MRNGCrypto.decrypt(base64: node.attributes[key] ?? "", password: "new", iterations: 1000),
                           value, key)
        }
    }

    func testWhatDoesNotOpenIsReportedAndNothingIsApplied() throws {
        let node = MRNGNode.makeConnection(name: "rdp")
        node.attributes["Password"] = try seal("p", "old")
        node.attributes["RDGatewayPassword"] = try seal("g", "older")
        let before = node.attributes["Password"]
        let plan = try XCTUnwrap(document(node).resealSecrets(
            open: { MRNGCrypto.decrypt(base64: $0, password: "old", iterations: 1000) },
            newPassword: "new", iterations: 1000))
        XCTAssertEqual(plan.unreadable.map(\.attribute), ["RDGatewayPassword"])
        XCTAssertEqual(node.attributes["Password"], before)
    }
}
