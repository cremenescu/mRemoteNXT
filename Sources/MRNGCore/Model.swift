// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// A node in the connection tree: either a Container (folder) or a Connection.
public final class MRNGNode: Identifiable, Hashable {
    public static func == (lhs: MRNGNode, rhs: MRNGNode) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    public let id: String
    public let isContainer: Bool
    /// All raw XML attributes (kept for fidelity and round-trip on save).
    public var attributes: [String: String]
    public weak var parent: MRNGNode?
    public var children: [MRNGNode] = []
    /// The text of a <PluginData> child element (schema 2.8): plugin settings this app does
    /// not use but must write back, or saving would delete them.
    public var pluginData: String?

    /// Name is always read from attributes (stays in sync with edits).
    public var name: String { attributes["Name"] ?? "(no name)" }

    public init(id: String, name: String, isContainer: Bool, attributes: [String: String]) {
        self.id = id
        self.isContainer = isContainer
        self.attributes = attributes
        self.attributes["Name"] = name
        // The file carries the id as the "Id" attribute and the serializer writes the
        // attributes, so the two must agree. Setting it here covers every way a node is
        // born: parsed (same value written back), copied (the copy's new id replaces the
        // original's, which used to travel along and put two nodes with one Id in the
        // file), and created in the app (which used to write no Id at all, so the node
        // got a new random one on every launch and nothing could refer to it — not a
        // restored session, not a jump host).
        self.attributes["Id"] = id
    }

    // MARK: - Tree mutations (editing)

    public func addChild(_ node: MRNGNode, at index: Int? = nil) {
        node.parent?.children.removeAll { $0 === node }
        node.parent = self
        if let index, index >= 0, index <= children.count { children.insert(node, at: index) }
        else { children.append(node) }
    }

    public func removeFromParent() {
        parent?.children.removeAll { $0 === self }
        parent = nil
    }

    /// True if `ancestor` is a (strict) ancestor of this node — used to forbid
    /// moving a folder into itself.
    public func isDescendant(of ancestor: MRNGNode) -> Bool {
        var p = parent
        while let cur = p { if cur === ancestor { return true }; p = cur.parent }
        return false
    }

    public func setAttribute(_ key: String, _ value: String) {
        attributes[key] = value
    }

    public func deepCopy(name: String? = nil) -> MRNGNode {
        var copiedAttributes = attributes
        let copiedName = name ?? self.name
        copiedAttributes["Name"] = copiedName
        // The init overwrites the copied "Id" attribute with this fresh one.
        let copied = MRNGNode(
            id: UUID().uuidString.lowercased(),
            name: copiedName,
            isContainer: isContainer,
            attributes: copiedAttributes
        )
        copied.pluginData = pluginData
        for child in children {
            copied.addChild(child.deepCopy())
        }
        return copied
    }

    // MARK: - Factories for new nodes (with mRemoteNG default attributes)

    public static func makeConnection(name: String, protocolType: String = "RDP",
                                      hostname: String = "") -> MRNGNode {
        var a = defaultAttributes(container: false)
        a["Name"] = name
        a["Protocol"] = protocolType
        a["Hostname"] = hostname
        a["Port"] = defaultPortString(for: protocolType)
        return MRNGNode(id: UUID().uuidString.lowercased(), name: name, isContainer: false, attributes: a)
    }

    public static func makeContainer(name: String) -> MRNGNode {
        var a = defaultAttributes(container: true)
        a["Name"] = name
        return MRNGNode(id: UUID().uuidString.lowercased(), name: name, isContainer: true, attributes: a)
    }

    private static func defaultPortString(for proto: String) -> String {
        switch proto {
        case "SSH1", "SSH2": return "22"
        case "Telnet": return "23"
        case "VNC": return "5900"
        case "HTTP": return "80"
        case "HTTPS": return "443"
        case "IntApp": return "0"
        default: return "3389"
        }
    }

    private static func defaultAttributes(container: Bool) -> [String: String] {
        var a: [String: String] = [
            "Type": container ? "Container" : "Connection",
            "Expanded": container ? "true" : "false",
            "Descr": "", "Icon": "mRemoteNG", "Panel": "General",
            "Username": "", "Domain": "", "Password": "", "Hostname": "",
            "Protocol": "RDP", "PuttySession": "Default Settings", "Port": "3389",
            "ConnectToConsole": "false", "UseCredSsp": "true", "RenderingEngine": "IE",
            "ICAEncryptionStrength": "EncrBasic", "RDPAuthenticationLevel": "NoAuth",
            "RDPMinutesToIdleTimeout": "0", "RDPAlertIdleTimeout": "false", "LoadBalanceInfo": "",
            "Colors": "Colors16Bit", "Resolution": "FitToWindow", "AutomaticResize": "true",
            "DisplayWallpaper": "false", "DisplayThemes": "false", "EnableFontSmoothing": "false",
            "EnableDesktopComposition": "false", "CacheBitmaps": "false", "RedirectDiskDrives": "false",
            "RedirectPorts": "false", "RedirectPrinters": "false", "RedirectSmartCards": "false",
            "RedirectSound": "DoNotPlay", "SoundQuality": "Dynamic", "RedirectKeys": "false",
            "Connected": "false", "PreExtApp": "", "PostExtApp": "", "MacAddress": "",
            "UserField": "", "ExtApp": "", "VNCCompression": "CompNone", "VNCEncoding": "EncHextile",
            "VNCAuthMode": "AuthVNC", "VNCProxyType": "ProxyNone", "VNCProxyIP": "",
            "VNCProxyPort": "0", "VNCProxyUsername": "", "VNCProxyPassword": "", "VNCColors": "ColNormal",
            "VNCSmartSizeMode": "SmartSAspect", "VNCViewOnly": "false", "RDGatewayUsageMethod": "Never",
            "RDGatewayHostname": "", "RDGatewayUseConnectionCredentials": "Yes", "RDGatewayUsername": "",
            "RDGatewayPassword": "", "RDGatewayDomain": "",
        ]
        let inheritFalse = [
            "InheritCacheBitmaps", "InheritColors", "InheritDescription", "InheritDisplayThemes",
            "InheritDisplayWallpaper", "InheritEnableFontSmoothing", "InheritEnableDesktopComposition",
            "InheritDomain", "InheritIcon", "InheritPanel", "InheritPassword", "InheritPort",
            "InheritProtocol", "InheritPuttySession", "InheritRedirectDiskDrives", "InheritRedirectKeys",
            "InheritRedirectPorts", "InheritRedirectPrinters", "InheritRedirectSmartCards",
            "InheritRedirectSound", "InheritSoundQuality", "InheritResolution", "InheritAutomaticResize",
            "InheritUseConsoleSession", "InheritUseCredSsp", "InheritRenderingEngine", "InheritUsername",
            "InheritICAEncryptionStrength", "InheritRDPAuthenticationLevel",
            "InheritRDPMinutesToIdleTimeout", "InheritRDPAlertIdleTimeout", "InheritLoadBalanceInfo",
            "InheritPreExtApp", "InheritPostExtApp", "InheritMacAddress", "InheritUserField",
            "InheritExtApp", "InheritVNCCompression", "InheritVNCEncoding", "InheritVNCAuthMode",
            "InheritVNCProxyType", "InheritVNCProxyIP", "InheritVNCProxyPort", "InheritVNCProxyUsername",
            "InheritVNCProxyPassword", "InheritVNCColors", "InheritVNCSmartSizeMode", "InheritVNCViewOnly",
            "InheritRDGatewayUsageMethod", "InheritRDGatewayHostname",
            "InheritRDGatewayUseConnectionCredentials", "InheritRDGatewayUsername",
            "InheritRDGatewayPassword", "InheritRDGatewayDomain",
        ]
        for k in inheritFalse { a[k] = "false" }
        return a
    }

    /// Resolve an attribute taking inheritance from the parent into account
    /// (Inherit<flag>="true").
    public func resolved(_ key: String, inheritKey: String) -> String? {
        if attributes[inheritKey] == "true", let parent = parent {
            return parent.resolved(key, inheritKey: inheritKey)
        }
        return attributes[key]
    }

    // Accessors with inheritance for the fields relevant at connect/display time.
    public var protocolType: String { resolved("Protocol", inheritKey: "InheritProtocol") ?? "RDP" }
    // mRemoteNG has no InheritHostname. Trimmed because a host pasted with a stray line
    // break in front of it was stored that way, and ssh then went looking for "\n172…" —
    // a connection that fails for no visible reason. No real host name starts or ends with
    // whitespace, so nothing legitimate is lost.
    public var hostname: String {
        (attributes["Hostname"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public var port: Int { Int(resolved("Port", inheritKey: "InheritPort") ?? "") ?? defaultPort }
    public var username: String { resolved("Username", inheritKey: "InheritUsername") ?? "" }
    public var domain: String { resolved("Domain", inheritKey: "InheritDomain") ?? "" }
    public var encryptedPassword: String { resolved("Password", inheritKey: "InheritPassword") ?? "" }
    public var puttySession: String { resolved("PuttySession", inheritKey: "InheritPuttySession") ?? "" }
    /// mRemoteNG's per-connection disk-drive redirect flag. Native attribute, so it
    /// round-trips with mRemoteNG; on macOS it gates the folder chosen in Settings
    /// rather than exposing every local drive.
    /// Whether this connection shares a folder with the session. The attribute changed
    /// meaning upstream: schema 2.6 wrote the booleans "true"/"false", schema 2.8 writes
    /// the RDPDiskDrives enum (None/Local/All/Custom). Accept both so a file written by
    /// either mRemoteNG version reads correctly.
    public var redirectDiskDrives: Bool {
        let v = (resolved("RedirectDiskDrives", inheritKey: "InheritRedirectDiskDrives") ?? "false")
        return v == "true" || v == "All" || v == "Local" || v == "Custom"
    }
    /// mRemoteNG 2.8's per-connection custom drive spec. On Windows it holds drive
    /// letters; on macOS there are no drive letters, so we use it for the absolute path
    /// of the folder to share. Native attribute with inheritance, so it can be set once
    /// on a parent folder — and it survives a round-trip through mRemoteNG untouched.
    public var redirectDiskDrivesCustom: String {
        resolved("RedirectDiskDrivesCustom", inheritKey: "InheritRedirectDiskDrivesCustom") ?? ""
    }
    /// mRemoteNG's "Server Authentication": NoAuth, WarnOnFailedAuth or AuthRequired.
    /// See RDPCertificateTrust.effectivePolicy for how each is read.
    public var rdpAuthenticationLevel: String {
        resolved("RDPAuthenticationLevel", inheritKey: "InheritRDPAuthenticationLevel") ?? "NoAuth"
    }
    /// mRemoteNG's RDPSounds: BringToThisComputer, LeaveAtRemoteComputer or DoNotPlay.
    public var redirectSound: String {
        resolved("RedirectSound", inheritKey: "InheritRedirectSound") ?? "DoNotPlay"
    }
    /// mRemoteNG's RDPResolutions: FitToWindow, Fullscreen, SmartSize or Res<W>x<H>.
    public var resolution: String {
        resolved("Resolution", inheritKey: "InheritResolution") ?? "FitToWindow"
    }
    /// With FitToWindow: follow the window as it is resized, rather than keep the size the
    /// session started with.
    public var automaticResize: Bool {
        (resolved("AutomaticResize", inheritKey: "InheritAutomaticResize") ?? "true") != "false"
    }
    // RD Gateway: mRemoteNG's own attributes, all inheritable, so a gateway set once on a
    // folder serves every connection under it.
    /// "Never", "Always" or "Detect".
    public var gatewayUsageMethod: String {
        resolved("RDGatewayUsageMethod", inheritKey: "InheritRDGatewayUsageMethod") ?? "Never"
    }
    public var gatewayHostname: String {
        (resolved("RDGatewayHostname", inheritKey: "InheritRDGatewayHostname") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// "Yes" (log on to the gateway as the connection), "No" (its own credentials below),
    /// "ExternalCredentialProvider" (its own, from a provider; see Logon.swift), or
    /// mRemoteNG's "SmartCard".
    public var gatewayUseConnectionCredentials: String {
        resolved("RDGatewayUseConnectionCredentials", inheritKey: "InheritRDGatewayUseConnectionCredentials") ?? "Yes"
    }
    public var gatewayUsername: String {
        resolved("RDGatewayUsername", inheritKey: "InheritRDGatewayUsername") ?? ""
    }
    public var gatewayDomain: String {
        resolved("RDGatewayDomain", inheritKey: "InheritRDGatewayDomain") ?? ""
    }
    public var gatewayEncryptedPassword: String {
        resolved("RDGatewayPassword", inheritKey: "InheritRDGatewayPassword") ?? ""
    }
    /// Attribute holding the id of another connection to reach this one through
    /// (`ssh -J`). mRemoteNG has no field for a jump host at all, so this name is ours and
    /// carries a prefix: the serializer writes attributes it does not recognise back out
    /// untouched, and mRemoteNG ignores them — the cost being that saving the file from
    /// mRemoteNG on Windows drops the setting.
    public static let jumpConnectionAttribute = "NXTJumpConnectionId"

    /// Id of the connection used as a jump host, or "" for a direct connection.
    ///
    /// Deliberately not inheritable: a folder of servers rarely shares one bastion for
    /// all of them, and an inherited jump host that quietly applies to a machine already
    /// inside the network would route it the long way round for no reason.
    public var jumpConnectionID: String { attributes[MRNGNode.jumpConnectionAttribute] ?? "" }

    /// The hops to pass to `ssh -J`, outermost first — the order ssh dials them in.
    ///
    /// `resolve` looks an id up in the document. The walk stops at an id that names nothing
    /// (a deleted bastion leaves the connection direct rather than unusable), at a folder,
    /// and at anything already visited: two connections naming each other is a cycle a
    /// person can create in the editor in two clicks, and it must not become a hang.
    public func jumpChain(resolve: (String) -> MRNGNode?) -> [MRNGNode] {
        var chain: [MRNGNode] = []
        var seen: Set<String> = [id]
        var next = jumpConnectionID
        while !next.isEmpty, !seen.contains(next), let hop = resolve(next), !hop.isContainer {
            chain.append(hop)
            seen.insert(next)
            next = hop.jumpConnectionID
        }
        // Collected nearest-first (this connection's own jump host, then its jump host);
        // ssh wants the far end of the chain first, since that is the one it dials.
        return chain.reversed()
    }

    public var descr: String { resolved("Descr", inheritKey: "InheritDescription") ?? "" }
    public var icon: String { resolved("Icon", inheritKey: "InheritIcon") ?? "mRemoteNG" }
    public var panel: String { resolved("Panel", inheritKey: "InheritPanel") ?? "" }
    public var expanded: Bool { attributes["Expanded"] == "true" }
    public var externalApp: String { resolved("ExtApp", inheritKey: "InheritExtApp") ?? "" }

    /// Default port per protocol when none is specified.
    private var defaultPort: Int { Self.defaultPort(for: protocolType) }

    /// The port a protocol uses when none is set; 0 for one with no port of its own.
    public static func defaultPort(for protocolType: String) -> Int {
        switch protocolType {
        case "SSH1", "SSH2": return 22
        case "Telnet": return 23
        case "RDP": return 3389
        case "VNC": return 5900
        case "HTTP": return 80
        case "HTTPS": return 443
        case "Rlogin": return 513
        default: return 0
        }
    }
}

/// The confCons.xml document: encryption parameters + the array of root nodes.
public struct ConfCons {
    public var encryptionEngine: String
    public var blockCipherMode: String
    public var kdfIterations: Int
    public var fullFileEncryption: Bool
    public var protected: String
    public var confVersion: String
    public var roots: [MRNGNode]
    /// Nodes whose Id was rewritten on load because another node already had it. Such a
    /// file cannot be worked with as it is — every lookup by id lands on the first of the
    /// pair — so the parser repairs it and reports how many, and the app saves the repair.
    public var repairedDuplicateIDs: Int = 0

    public init(encryptionEngine: String, blockCipherMode: String, kdfIterations: Int,
                fullFileEncryption: Bool, protected: String, confVersion: String,
                roots: [MRNGNode]) {
        self.encryptionEngine = encryptionEngine
        self.blockCipherMode = blockCipherMode
        self.kdfIterations = kdfIterations
        self.fullFileEncryption = fullFileEncryption
        self.protected = protected
        self.confVersion = confVersion
        self.roots = roots
    }

    /// All nodes (DFS), containers included.
    public func allNodes() -> [MRNGNode] {
        var out: [MRNGNode] = []
        func walk(_ n: MRNGNode) { out.append(n); n.children.forEach(walk) }
        roots.forEach(walk)
        return out
    }
}
