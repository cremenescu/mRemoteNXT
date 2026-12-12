// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// The app's settings as a file, confSettings.xml, the counterpart of confCons.xml: written
/// out so a reinstall, or another Mac, can read them back.
///
/// Only the format lives here, elements with attributes written and read back, so it can be
/// tested without the app. Which settings go in it, and how each one is checked and applied,
/// is the app's table (App/SettingsFile.swift).
///
/// One element per page of Settings, its settings as attributes, in the order of the pages;
/// lists such as the external tools as an element per item:
///
///     <mRemoteNXTSettings ConfVersion="1.0" App="0.10.0 (123)" Saved="2026-12-12T10:41:07+02:00">
///       <General Language="en" RestoreWindows="true" ... />
///       <ExternalTools>
///         <Tool Name="Ping" CommandLine="ping -c 5 %Host%" />
///       </ExternalTools>
///     </mRemoteNXTSettings>
public enum SettingsFile {
    public static let rootName = "mRemoteNXTSettings"
    public static let formatVersion = "1.0"
    public static let defaultFileName = "confSettings.xml"

    public struct Attribute: Equatable {
        public let name: String
        public let value: String
        public init(_ name: String, _ value: String) {
            self.name = name
            self.value = value
        }
    }

    public struct Element: Equatable {
        public var name: String
        public var attributes: [Attribute]
        public var children: [Element]

        public init(_ name: String, _ attributes: [Attribute] = [], children: [Element] = []) {
            self.name = name
            self.attributes = attributes
            self.children = children
        }

        public func value(_ attribute: String) -> String? {
            attributes.first { $0.name == attribute }?.value
        }
    }

    /// A file as read back.
    public struct Document: Equatable {
        public var formatVersion: String?
        /// The version of mRemoteNXT that wrote it, as its Settings window shows it.
        public var app: String?
        public var saved: Date?
        public var elements: [Element]
    }

    public enum ReadError: Error, Equatable {
        /// Not XML at all, or broken.
        case unreadable(String)
        /// XML, but of something else: a confCons.xml chosen by mistake, say.
        case notSettings(root: String)
    }

    // MARK: - Writing

    /// The text of the file. Leaving `app` and `saved` out gives what two states are compared
    /// by: they change on every write without any setting having changed.
    public static func xml(_ elements: [Element], app: String?, saved: Date?) -> String {
        var root = [Attribute("ConfVersion", formatVersion)]
        if let app { root.append(Attribute("App", app)) }
        if let saved { root.append(Attribute("Saved", timestamp(saved))) }
        var out = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        out += "<" + rootName + attributeText(root) + ">\n"
        for e in elements { write(e, indent: "  ", into: &out) }
        out += "</" + rootName + ">\n"
        return out
    }

    private static func write(_ e: Element, indent: String, into out: inout String) {
        out += indent + "<" + e.name + attributeText(e.attributes)
        guard !e.children.isEmpty else {
            out += " />\n"
            return
        }
        out += ">\n"
        for c in e.children { write(c, indent: indent + "  ", into: &out) }
        out += indent + "</" + e.name + ">\n"
    }

    private static func attributeText(_ attributes: [Attribute]) -> String {
        attributes.map { " \($0.name)=\"\(escape($0.value))\"" }.joined()
    }

    /// An attribute value as XML keeps it. Tabs and line breaks become character references,
    /// since a parser turns the bare ones into spaces; the other control characters are not
    /// allowed in XML 1.0 at all, not even as references, so they are dropped.
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t": out += "&#9;"
            case "\n": out += "&#10;"
            case "\r": out += "&#13;"
            default:
                if u.value < 0x20 || u.value == 0xFFFE || u.value == 0xFFFF { continue }
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    /// Local time with its offset, so a person reading the file sees their own clock.
    public static func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f.string(from: date)
    }

    // MARK: - Reading

    public static func read(_ data: Data) throws -> Document {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else {
            if let root = reader.root, root.name != rootName {
                throw ReadError.notSettings(root: root.name)
            }
            throw ReadError.unreadable(parser.parserError?.localizedDescription ?? "")
        }
        guard root.name == rootName else { throw ReadError.notSettings(root: root.name) }
        return Document(formatVersion: root.value("ConfVersion"),
                        app: root.value("App"),
                        saved: root.value("Saved").flatMap { ISO8601DateFormatter().date(from: $0) },
                        elements: root.children)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private(set) var root: Element?
        private var stack: [Element] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            // XMLParser hands the attributes over as a dictionary, which has no order; sorted
            // by name, what is listed from them comes out the same every time.
            let attributes = attributeDict.sorted { $0.key < $1.key }.map { Attribute($0.key, $0.value) }
            let e = Element(elementName, attributes)
            if stack.isEmpty, root != nil {
                // A second root is not well-formed XML; XMLParser reports it as well.
                parser.abortParsing()
                return
            }
            if stack.isEmpty { root = e }
            stack.append(e)
            // Stop at the root's name: a confCons.xml chosen by mistake is told apart at once,
            // without reading a large file to the end.
            if stack.count == 1, elementName != SettingsFile.rootName { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            guard let done = stack.popLast() else { return }
            if stack.isEmpty {
                root = done
            } else {
                stack[stack.count - 1].children.append(done)
            }
        }
    }
}

/// The copies kept in a `backups` folder next to a file, as mRemoteNG does
/// (FileBackupCreator + FileBackupPruner): one before every write, the newest N kept.
///
/// Named after the file they are copies of, with the time in the name:
/// `backups/confCons-2026-12-12_104107.xml`. Several files can share one folder and so one
/// `backups`; each rotates only its own copies, so one file's rotation never deletes another's.
public enum FileBackups {
    public static let folderName = "backups"

    /// Where a copy of `url` made at `date` goes.
    public static func copyURL(for url: URL, at date: Date) -> URL {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HHmmss"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        return folder(for: url)
            .appendingPathComponent("\(base(of: url))-\(fmt.string(from: date)).xml")
    }

    /// Copy the file aside before it is overwritten, then drop the oldest copies beyond `keep`.
    ///
    /// A `keep` of 0 only stops new copies; it does not delete the ones already there.
    /// mRemoteNG's pruner would remove all of them, and quietly throwing away every backup
    /// because a setting was changed is not a trade worth making.
    public static func backUp(_ url: URL, keep: Int, now: Date = Date()) {
        guard keep > 0, FileManager.default.fileExists(atPath: url.path) else { return }
        guard let dir = makeFolder(for: url) else { return }
        try? FileManager.default.copyItem(at: url, to: freeCopyURL(for: url, at: now))
        prune(dir, base: base(of: url), keep: keep)
    }

    /// Put `data` among the copies of `url`, as if it had been the file: the settings in use
    /// are kept this way before an import replaces them, so the import can be undone by
    /// importing the copy.
    public static func store(_ data: Data, asCopyOf url: URL, keep: Int, now: Date = Date()) {
        guard keep > 0, let dir = makeFolder(for: url) else { return }
        try? data.write(to: freeCopyURL(for: url, at: now), options: .withoutOverwriting)
        prune(dir, base: base(of: url), keep: keep)
    }

    public static func prune(_ dir: URL, base: String, keep: Int) {
        guard let all = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil) else { return }
        // Strict match on our own naming, so nothing else kept in that folder is ever a
        // candidate for deletion.
        let escaped = NSRegularExpression.escapedPattern(for: base)
        guard let re = try? NSRegularExpression(
                pattern: "^\(escaped)-\\d{4}-\\d{2}-\\d{2}_\\d{6}\\.xml$") else { return }
        let mine = all.map(\.lastPathComponent).filter { name in
            re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
        // The stamp sorts lexicographically, so descending by name is newest first.
        for name in mine.sorted(by: >).dropFirst(keep) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// The name for a copy made at `now`, a second later for each one already taken: two
    /// copies in the same second (the settings in use kept just before an import, then the
    /// imported file itself when it is written again) both stay.
    private static func freeCopyURL(for url: URL, at now: Date) -> URL {
        var candidate = copyURL(for: url, at: now)
        var step = 0
        while FileManager.default.fileExists(atPath: candidate.path), step < 60 {
            step += 1
            candidate = copyURL(for: url, at: now.addingTimeInterval(TimeInterval(step)))
        }
        return candidate
    }

    private static func folder(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
    }

    private static func makeFolder(for url: URL) -> URL? {
        let dir = folder(for: url)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return nil
        }
    }

    private static func base(of url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }
}
