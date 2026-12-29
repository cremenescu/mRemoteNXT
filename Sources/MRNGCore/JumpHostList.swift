// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// The list a connection's jump host is chosen from: first the ones the file already has, the
/// most used on top, then every SSH connection in its folder, in the order of the file. Typing
/// leaves the ones it finds, by name, address or folder.
public struct JumpHostList: Identifiable {
    public enum Row: Equatable {
        /// No jump host.
        case direct
        /// The headings over the two parts.
        case used, all
        /// A folder, under `depth` others. It says where the connections below it are.
        case folder(MRNGNode, depth: Int)
        /// A connection. `depth` counts the folders above it, and is nil where it is listed
        /// without them: among the used ones and in what a search found.
        case host(MRNGNode, depth: Int?)

        public var canBeChosen: Bool {
            switch self {
            case .direct, .host: return true
            case .used, .all, .folder: return false
            }
        }
    }

    public let id = UUID()
    public private(set) var typed = ""
    public private(set) var rows: [Row]
    /// The row Return chooses, nil when nothing was found.
    public private(set) var marked: Int?

    private struct Host {
        let node: MRNGNode
        let name: String
        let addressAndFolders: String
    }

    private let direct: String
    /// In the order of their names.
    private let hosts: [Host]
    private let everything: [Row]
    /// What the connection goes through now, nil when it is made directly.
    private let chosen: MRNGNode?

    /// `direct` is what the row for no jump host says, so that typing finds it too.
    public init(for connection: MRNGNode, in document: ConfCons, direct: String) {
        let nodes = document.allNodes()
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ssh = nodes.filter { !$0.isContainer && ["SSH1", "SSH2"].contains($0.protocolType) }
        // Not itself, nor one that is reached through it: that would close a loop, and a loop
        // has no first machine to dial.
        let offered = ssh.filter { host in
            host !== connection && !host.jumpChain(resolve: { byID[$0] }).contains { $0 === connection }
        }
        let byName = offered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        var uses: [String: Int] = [:]
        for node in ssh where !node.jumpConnectionID.isEmpty { uses[node.jumpConnectionID, default: 0] += 1 }
        let used = byName.filter { uses[$0.id] != nil }.sorted { uses[$0.id]! > uses[$1.id]! }

        let shown = Set(offered)
        func inFolders(_ nodes: [MRNGNode], _ depth: Int) -> [Row] {
            nodes.flatMap { node -> [Row] in
                guard node.isContainer else { return shown.contains(node) ? [.host(node, depth: depth)] : [] }
                let inside = inFolders(node.children, depth + 1)
                return inside.isEmpty ? [] : [.folder(node, depth: depth)] + inside
            }
        }
        let folders = inFolders(document.roots, 0)

        self.direct = Self.folded(direct)
        hosts = byName.map {
            Host(node: $0, name: Self.folded($0.name),
                 addressAndFolders: Self.folded($0.hostname + " " + Self.folders(of: $0)))
        }
        everything = [.direct]
            + (used.isEmpty ? folders : [.used] + used.map { .host($0, depth: nil) } + [.all] + folders)
        // The last one of the route: nothing when the chosen connection is no longer in the file.
        chosen = connection.jumpChain(resolve: { byID[$0] }).last
        rows = everything
        marked = start
    }

    /// The folders a connection is in, from the top of the tree down.
    public static func folders(of node: MRNGNode) -> String {
        var names: [String] = []
        var up = node.parent
        while let folder = up { names.append(folder.name); up = folder.parent }
        return names.reversed().joined(separator: " › ")
    }

    public func isChosen(_ row: Row) -> Bool {
        switch row {
        case .direct: return chosen == nil
        case .host(let node, _): return node === chosen
        case .used, .all, .folder: return false
        }
    }

    /// The row the list opens on. A connection that stopped being SSH after it was chosen is not
    /// in it any more.
    private var start: Int { everything.firstIndex(where: isChosen) ?? 0 }

    // MARK: - Searching

    /// Leaves the connections that have every word of `text` in their name, address or folders,
    /// in any order, whatever the case and the accents, and marks the first one. Those that have
    /// them all in the name come first.
    public mutating func type(_ text: String) {
        typed = text
        // The dash of "name — address", as the editor shows a connection, is not a word.
        let words = text.split(whereSeparator: \.isWhitespace).filter { $0 != "—" }.map { Self.folded(String($0)) }
        guard !words.isEmpty else {
            rows = everything
            marked = start
            return
        }
        func inName(_ host: Host) -> Bool { words.allSatisfy { host.name.contains($0) } }
        func anywhere(_ host: Host) -> Bool {
            words.allSatisfy { host.name.contains($0) || host.addressAndFolders.contains($0) }
        }
        let found = hosts.filter(inName) + hosts.filter { !inName($0) && anywhere($0) }
        rows = (words.allSatisfy { direct.contains($0) } ? [.direct] : [])
            + found.map { .host($0.node, depth: nil) }
        marked = rows.isEmpty ? nil : 0
    }

    /// Marks the next row that can be chosen, down for 1 and up for -1. Past the last one the
    /// mark stays where it is.
    public mutating func move(_ step: Int) {
        guard var next = marked else { return }
        repeat { next += step } while rows.indices.contains(next) && !rows[next].canBeChosen
        if rows.indices.contains(next) { marked = next }
    }

    /// Without case, accents and the letters that only some languages have: "lodz" finds "Łódź".
    private static func folded(_ text: String) -> String {
        (text.applyingTransform(StringTransform("Latin-ASCII"), reverse: false) ?? text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
