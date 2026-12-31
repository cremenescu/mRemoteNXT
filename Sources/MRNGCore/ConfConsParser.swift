// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

public enum ConfConsError: Error {
    case fileNotReadable
    case noRootElement
    case fullFileEncryptionUnsupported
    /// The whole file is encrypted and the password tried does not open it. The check is
    /// the file's own, to try a candidate against before opening it again.
    case passwordRequired(PasswordCheck)
    /// The root's KdfIterations is a number outside `MRNGCrypto.kdfIterationsRange`, given as
    /// the file has it, white space trimmed. No key can be derived with it, so nothing is
    /// opened from the file.
    case kdfIterationsOutOfRange(String)
}

/// What a candidate master password has to open, for a file encrypted as a whole.
public enum PasswordCheck {
    /// The root `Protected` value of a file in the AES-GCM scheme (ConfVersion 2.6 and later).
    case sealed(protected: String, iterations: Int)
    /// A file mRemoteNG 1.75 or older encrypted as a whole: no XML at all, one legacy blob.
    case legacyFile(blob: String)

    public func accepts(_ password: String) -> Bool {
        switch self {
        case .sealed(let protected, let iterations):
            return MRNGCrypto.passwordIsCorrect(protectedBase64: protected, password: password,
                                                iterations: iterations)
        case .legacyFile(let blob):
            return ConfConsParser.openLegacyFile(blob, password: password) != nil
        }
    }
}

/// SAX parser for confCons.xml (mRemoteNG format, ConfVersion 2.x).
public final class ConfConsParser: NSObject, XMLParserDelegate {
    private var stack: [MRNGNode] = []
    private var roots: [MRNGNode] = []

    private var encryptionEngine = "AES"
    private var blockCipherMode = "GCM"
    private var kdfIterations = 1000
    private var fullFileEncryption = false
    private var protectedValue = ""
    private var confVersion = ""
    private var foundRoot = false
    private var seenIDs: Set<String> = []
    /// Text directly inside the root element: with full-file encryption, the whole content.
    private var rootText = ""
    private var inRoot = false
    private var pluginText: String?
    private var repairedDuplicateIDs = 0
    /// Why the delegate stopped the parse itself, thrown in place of the parser's own error.
    private var rejection: ConfConsError?

    /// `password` opens a file encrypted as a whole; for any other file it is not needed
    /// here (passwords inside are decrypted when used).
    public static func parse(fileURL: URL, password: String = MRNGCrypto.defaultPassword) throws -> ConfCons {
        guard let data = try? Data(contentsOf: fileURL) else { throw ConfConsError.fileNotReadable }
        return try parse(data: data, password: password)
    }

    private static func run(_ data: Data) throws -> ConfConsParser {
        let parser = XMLParser(data: data)
        let delegate = ConfConsParser()
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw delegate.rejection ?? parser.parserError ?? ConfConsError.noRootElement
        }
        guard delegate.foundRoot else { throw ConfConsError.noRootElement }
        return delegate
    }

    public static func parse(data: Data, password: String = MRNGCrypto.defaultPassword) throws -> ConfCons {
        var data = data
        // mRemoteNG 1.75 and older, told to encrypt the complete file, wrote no XML at all:
        // the whole document, root included, is one legacy blob (what its
        // XmlConnectionsDecryptor.LegacyFullFileDecrypt opens).
        let legacyBlob = legacyFileBlob(data)
        if let legacyBlob {
            guard let xml = openLegacyFile(legacyBlob, password: password) else {
                throw ConfConsError.passwordRequired(.legacyFile(blob: legacyBlob))
            }
            data = Data(xml.utf8)
        }
        let header = try run(data)
        var delegate = header
        if header.fullFileEncryption {
            // Everything between the root's tags is one encrypted blob of the nodes. Opened,
            // it is parsed on its own inside a bare root; the root's attributes stay the file's.
            let blob = header.rootText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !blob.isEmpty {
                guard let inner = MRNGCrypto.decrypt(base64: blob, password: password,
                                                     iterations: header.kdfIterations) else {
                    throw ConfConsError.passwordRequired(.sealed(protected: header.protectedValue,
                                                                 iterations: header.kdfIterations))
                }
                let wrapped = "<?xml version=\"1.0\" encoding=\"utf-8\"?><mrng:Connections xmlns:mrng=\"http://mremoteng.org\">"
                    + inner + "</mrng:Connections>"
                delegate = try run(Data(wrapped.utf8))
            }
        }
        var doc = ConfCons(
            encryptionEngine: header.encryptionEngine,
            blockCipherMode: header.blockCipherMode,
            kdfIterations: header.kdfIterations,
            fullFileEncryption: header.fullFileEncryption,
            protected: header.protectedValue,
            confVersion: header.confVersion,
            roots: delegate.roots
        )
        doc.repairedDuplicateIDs = delegate.repairedDuplicateIDs
        // Kept encrypted as a whole when it is saved, in the current scheme, as it was asked for.
        if legacyBlob != nil { doc.fullFileEncryption = true }
        return doc
    }

    /// The blob, when `data` is a whole file that mRemoteNG 1.75 or older encrypted, not XML:
    /// base64 text and nothing else, where XML would start with "<".
    static func legacyFileBlob(_ data: Data) -> String? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let base64 = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=").union(.whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.allSatisfy(base64.contains) else { return nil }
        return text
    }

    /// A KdfIterations value read the way mRemoteNG reads it, with .NET's int.Parse: white
    /// space around the number and a sign in front are allowed. Nil when the text is not a
    /// number, which leaves the default of 1,000, as it always has here; a number outside
    /// `MRNGCrypto.kdfIterationsRange` throws `kdfIterationsOutOfRange`.
    static func kdfIterationCount(_ text: String) throws -> Int? {
        let number = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\u{0B}\u{0C}"))
        var digits = Substring(number)
        if digits.first == "+" || digits.first == "-" { digits = digits.dropFirst() }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isWholeNumber }) else { return nil }
        guard let count = Int(number), MRNGCrypto.kdfIterationsRange.contains(count) else {
            throw ConfConsError.kdfIterationsOutOfRange(number)
        }
        return count
    }

    /// The XML inside a whole-file legacy blob, or nil when `password` does not open it.
    public static func openLegacyFile(_ blob: String, password: String) -> String? {
        guard let xml = MRNGCrypto.legacyDecrypt(base64: blob, password: password) else { return nil }
        // A wrong password whose padding happens to come out valid gives garbage, not a document.
        return xml.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") ? xml : nil
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String,
                       namespaceURI: String?, qualifiedName qName: String?,
                       attributes attributeDict: [String: String]) {
        switch elementName {
        case "mrng:Connections", "Connections":
            foundRoot = true
            inRoot = true
            encryptionEngine = attributeDict["EncryptionEngine"] ?? encryptionEngine
            blockCipherMode = attributeDict["BlockCipherMode"] ?? blockCipherMode
            do {
                if let count = try Self.kdfIterationCount(attributeDict["KdfIterations"] ?? "") {
                    kdfIterations = count
                }
            } catch {
                rejection = error as? ConfConsError
                parser.abortParsing()
                return
            }
            fullFileEncryption = (attributeDict["FullFileEncryption"] ?? "false").lowercased() == "true"
            protectedValue = attributeDict["Protected"] ?? ""
            confVersion = attributeDict["ConfVersion"] ?? ""
        case "PluginData":
            pluginText = ""
        case "Node":
            // The first node to claim an Id keeps it; a later one gets a fresh id. Older
            // builds wrote a duplicate's copy with the original's Id, and a file with two
            // nodes under one Id has every lookup landing on the first of them.
            // mRemoteNG before 1.76 wrote .NET's "True"/"False"; everything here compares with
            // the lowercase spelling the newer ones write, and an inheritance flag read as off
            // would quietly cut a connection off from its folder's credentials. Saved back,
            // they come out lowercase — what mRemoteNG itself does with an old file.
            var attributeDict = attributeDict
            for (k, v) in attributeDict where v == "True" || v == "False" { attributeDict[k] = v.lowercased() }
            var id = attributeDict["Id"] ?? UUID().uuidString.lowercased()
            if seenIDs.contains(id) {
                id = UUID().uuidString.lowercased()
                repairedDuplicateIDs += 1
            }
            seenIDs.insert(id)
            let node = MRNGNode(
                id: id,
                name: attributeDict["Name"] ?? "(no name)",
                isContainer: (attributeDict["Type"] ?? "") == "Container",
                attributes: attributeDict
            )
            if let parent = stack.last {
                node.parent = parent
                parent.children.append(node)
            } else {
                roots.append(node)
            }
            stack.append(node)
        default:
            break
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        if pluginText != nil {
            pluginText! += string
        } else if inRoot && stack.isEmpty {
            rootText += string
        }
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String,
                       namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "mrng:Connections" || elementName == "Connections" { inRoot = false }
        if elementName == "PluginData" {
            stack.last?.pluginData = pluginText
            pluginText = nil
        }
        if elementName == "Node" && !stack.isEmpty {
            stack.removeLast()
        }
    }
}
