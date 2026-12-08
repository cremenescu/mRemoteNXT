// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRNGCore

/// The connection editor, laid out like System Settings: the node and its pages on the
/// left, one page of grouped rows on the right, and at the bottom the node's place in the
/// tree next to Discard / Apply and close.
///
/// The pages follow the protocol — RDP has Display, Local resources and Gateway, VNC its
/// own Display — and a folder has them all, since what is set on it is what the
/// connections inside start from. A row whose value can come from a folder ends in a
/// chain: filled while it does, with that folder named under the row. The text fields of a
/// page all start after its longest field label and run to the chain.
struct EditorSheet: View {
    @EnvironmentObject var model: AppModel
    let nodeID: String

    enum Page: String, CaseIterable, Identifiable {
        case general, connection, credentials, display, local, gateway, vnc, advanced
        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .general: return "gearshape.fill"
            case .connection: return "globe"
            case .credentials: return "key.fill"
            case .display, .vnc: return "display"
            case .local: return "speaker.wave.2.fill"
            case .gateway: return "shield.lefthalf.filled"
            case .advanced: return "slider.horizontal.3"
            }
        }

        /// The square behind the symbol, in the System Settings colours.
        var tint: Color {
            switch self {
            case .general: return Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255)
            case .connection: return Color(red: 0x00 / 255, green: 0x7A / 255, blue: 0xFF / 255)
            case .credentials: return Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255)
            case .display: return Color(red: 0x5E / 255, green: 0x5C / 255, blue: 0xE6 / 255)
            case .local: return Color(red: 0xFF / 255, green: 0x37 / 255, blue: 0x5F / 255)
            case .gateway: return Color(red: 0x30 / 255, green: 0xB0 / 255, blue: 0xC7 / 255)
            case .vnc: return Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255)
            case .advanced: return Color(red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255)
            }
        }

        /// The name in the sidebar, where the group heading above says the protocol.
        var label: String {
            switch self {
            case .general: return t("Editor.Category.General")
            case .connection: return t("Editor.Category.Connection")
            case .credentials: return t("Editor.Category.Credentials")
            case .display, .vnc: return t("Editor.Display")
            case .local: return t("Editor.Page.LocalResources")
            case .gateway: return t("Editor.Page.Gateway")
            case .advanced: return t("Editor.Category.Advanced")
            }
        }

        /// The title over the page. A folder has every protocol's pages at once, so there
        /// the title says which protocol a page is for.
        func title(folder: Bool) -> String {
            switch self {
            case .display: return folder ? t("Editor.Page.RDPDisplay") : t("Editor.Display")
            case .local: return folder ? t("Editor.Page.RDPLocalResources") : t("Editor.Page.LocalResources")
            case .gateway: return folder ? t("Editor.Page.RDPGateway") : t("Editor.Gateway")
            case .vnc: return t("Editor.Page.VNCDisplay")
            default: return label
            }
        }

        /// On a folder, the pages whose values the connections inside start from.
        var holdsDefaults: Bool { self != .general && self != .advanced }
    }

    /// A line of the sidebar.
    private enum SidebarLine: Hashable {
        case page(Page)
        case heading(String)
        case gap
    }

    @State private var page: Page = .general
    /// Snapshot taken on open; used by the Discard button.
    @State private var snapshot: [String: String] = [:]
    @State private var dirtyAtOpen = false
    @State private var savesAtOpen = 0
    @State private var passwordPlain = ""
    @State private var passwordRevealed = false
    @State private var gatewayPasswordPlain = ""
    /// What the port did when the protocol was changed, said under the Connection rows.
    @State private var portNote: String?
    @State private var iconGridShown = false
    @State private var attributeFilter = ""

    private let protocols = ["RDP", "SSH2", "SSH1", "Telnet", "VNC", "HTTP", "HTTPS", "IntApp"]

    private var node: MRNGNode? { model.node(byID: nodeID) }

    var body: some View {
        VStack(spacing: 0) {
            if let node {
                let lines = sidebarLines(node)
                // A page the node no longer has, its protocol having changed, falls back to General.
                let shown = lines.contains(.page(page)) ? page : .general
                HStack(spacing: 0) {
                    sidebar(node, lines, selected: shown)
                        .frame(width: 216)
                    Divider()
                    detail(node, shown)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Spacer()
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 480, idealHeight: 580)
        .onAppear(perform: load)
    }

    // MARK: - Sidebar

    private func sidebarLines(_ node: MRNGNode) -> [SidebarLine] {
        let folder = node.isContainer, proto = node.protocolType
        var lines: [SidebarLine] = [.page(.general)]
        if folder { lines.append(.heading(t("Editor.Group.Defaults"))) }
        lines += [.page(.connection), .page(.credentials)]
        if folder || proto == "RDP" {
            lines += [.heading("RDP"), .page(.display), .page(.local), .page(.gateway)]
        }
        if folder || proto == "VNC" {
            lines += [.heading("VNC"), .page(.vnc)]
        }
        lines += [.gap, .page(.advanced)]
        return lines
    }

    private func sidebar(_ node: MRNGNode, _ lines: [SidebarLine], selected: Page) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                nodeCard(node)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    switch line {
                    case .page(let p):
                        SidebarPageButton(symbol: p.symbol, tint: p.tint, label: p.label,
                                          selected: p == selected) { page = p }
                    case .heading(let text):
                        SidebarHeading(text: text)
                    case .gap:
                        Color.clear.frame(height: 10)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
        }
        .background(Color.primary.opacity(0.04))
    }

    /// The node at the top of the sidebar: what it is and where it goes, which the tree
    /// does not say.
    private func nodeCard(_ node: MRNGNode) -> some View {
        HStack(spacing: 10) {
            NodeIconView(node: node, pixelated: true).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).fontWeight(.semibold).lineLimit(1)
                Text(metaLine(node))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .help(node.name)
    }

    private func metaLine(_ node: MRNGNode) -> String {
        if node.isContainer {
            return String(format: t("StatusBar.Elements"), node.children.count) + " · " + node.protocolType
        }
        let host = node.hostname
        return host.isEmpty ? node.protocolType : "\(node.protocolType) · \(host):\(node.port)"
    }

    // MARK: - Pages

    private func detail(_ node: MRNGNode, _ shown: Page) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shown.title(folder: node.isContainer))
                    .font(.system(size: 15, weight: .bold))
                if node.isContainer && shown.holdsDefaults {
                    Text(t("Editor.FolderDefaults"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            Form {
                switch shown {
                case .general: generalPage(node)
                case .connection: connectionPage(node)
                case .credentials: credentialsPage(node)
                case .display: displayPage(node)
                case .local: localPage(node)
                case .gateway: gatewayPage(node)
                case .vnc: vncPage(node)
                case .advanced: advancedPage(node)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .editorFieldLabels(fieldLabels(node, shown))
            .environment(\.editorChainColumn, node.parent != nil)
            .id(shown)
        }
    }

    /// The labels of the rows of a page whose control is a text field, as the page is drawn
    /// for the node now: every field of the page starts after the longest of them. Goes with
    /// the pages below, row for row: a text field added to a page is listed here too.
    private func fieldLabels(_ node: MRNGNode, _ page: Page) -> [String] {
        switch page {
        case .general:
            return [t("Editor.Field.Name"), t("Editor.Field.Description"), t("Editor.Field.Panel")]
        case .connection:
            return (node.isContainer ? [] : [t("Editor.Field.Host")]) + [t("Editor.Field.Port")]
        case .credentials:
            return [t("Editor.Field.Username")]
                + (hasDomain(node) ? [t("Editor.Field.Domain")] : [])
                + [t(node.usesOnePassword ? "Editor.Field.Item" : "Editor.Field.Password")]
        case .gateway:
            guard node.gatewayUsageMethod != "Never" else { return [] }
            guard node.gatewayUseConnectionCredentials != "Yes" else { return [t("Editor.Field.GatewayHost")] }
            return [t("Editor.Field.GatewayHost"), t("Editor.Field.Username"), t("Editor.Field.Domain"),
                    t(node.gatewayUsesOnePassword ? "Editor.Field.Item" : "Editor.Field.Password")]
        case .display, .local, .vnc, .advanced:
            return []
        }
    }

    @ViewBuilder private func generalPage(_ node: MRNGNode) -> some View {
        Section {
            plainRow(t("Editor.Field.Name"), fills: true) { textField(node, "Name", nil) }
            textRow(t("Editor.Field.Description"), node, "Descr", "InheritDescription")
            if !node.isContainer {
                row(t("Editor.Field.Icon"), node, "InheritIcon") { iconButton(node) }
            }
            textRow(t("Editor.Field.Panel"), node, "Panel", "InheritPanel")
        }
    }

    @ViewBuilder private func connectionPage(_ node: MRNGNode) -> some View {
        Section {
            pickerRow(t("Editor.Field.Protocol"), node, "Protocol", "InheritProtocol", fallback: "RDP",
                      options: protocols.map { PickerOption($0, $0) }) { pickProtocol(node, $0) }
            if !node.isContainer {
                // mRemoteNG has no InheritHostname: every connection has its own address.
                plainRow(t("Editor.Field.Host"), fills: true) { textField(node, "Hostname", nil) }
            }
            textRow(t("Editor.Field.Port"), node, "Port", "InheritPort",
                    notes: [portNote, node.isContainer ? t("Editor.FolderConnectionNote") : nil])
        }
        if !node.isContainer && isSSH(node) {
            Section {
                plainRow(t("Editor.Field.JumpHost"), notes: [jumpHint(node)]) {
                    Picker("", selection: jumpBinding(node)) {
                        Text(t("Editor.JumpHost.Direct")).tag("")
                        ForEach(jumpCandidates(for: node), id: \.id) { candidate in
                            Text(jumpCandidateLabel(candidate)).tag(candidate.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            } header: {
                Text(t("Editor.Route"))
            }
        }
        if !node.isContainer && node.protocolType == "IntApp" {
            // mRemoteNG's ExtApp: the External Tool (Settings › Tools) to run, by name.
            Section {
                pickerRow(t("Editor.Field.Tool"), node, "ExtApp", "InheritExtApp", fallback: "",
                          options: [PickerOption("", t("Editor.ExternalAppNone"))]
                            + model.externalTools.map { PickerOption($0.name, $0.name) },
                          notes: [t("Editor.ExternalAppHint")])
            } header: {
                Text(t("Editor.Field.ExternalApp"))
            }
        }
    }

    @ViewBuilder private func credentialsPage(_ node: MRNGNode) -> some View {
        Section {
            sourceRow(node, .connection, current: node.credentialProvider) { picked in
                node.attributes["ExternalCredentialProvider"] = picked
                node.attributes["InheritExternalCredentialProvider"] = "false"
                model.markDirty()
            }
            if node.usesOnePassword { itemRow(node, .connection) }
            textRow(t("Editor.Field.Username"), node, "Username", "InheritUsername")
            if hasDomain(node) {
                textRow(t("Editor.Field.Domain"), node, "Domain", "InheritDomain")
            }
            if !node.usesOnePassword { passwordRow(node) }
        }
        if node.isContainer || node.protocolType == "VNC" {
            Section {
                pickerRow(t("Editor.Field.VNCAuthMode"), node, "VNCAuthMode", "InheritVNCAuthMode",
                          fallback: VNCLogon.vnc.rawValue,
                          options: [PickerOption(VNCLogon.vnc.rawValue, t("Editor.VNC.AuthVNC")),
                                    PickerOption(VNCLogon.windows.rawValue, t("Editor.VNC.AuthWin"))],
                          notes: [t("Editor.VNC.AuthHint")])
            } header: {
                Text(t("Editor.VNC"))
            }
        }
    }

    /// mRemoteNG's own Resolution and AutomaticResize.
    @ViewBuilder private func displayPage(_ node: MRNGNode) -> some View {
        // mRemoteNG 1.78, whose files these are, no longer has the fixed sizes: it reads one as
        // SmartSize, and that is what it saves.
        let fixedSizeLost = node.resolution.hasPrefix("Res") && ["2.8", "2.9"].contains(model.doc?.confVersion ?? "")
        Section {
            pickerRow(t("Editor.Field.Resolution"), node, "Resolution", "InheritResolution",
                      fallback: "FitToWindow",
                      options: [PickerOption("FitToWindow", t("Editor.Resolution.FitToWindow")),
                                PickerOption("SmartSize", t("Editor.Resolution.SmartSize")),
                                PickerOption("Fullscreen", t("Editor.Resolution.Fullscreen"))]
                        + Self.fixedResolutions.map { PickerOption("Res\($0)", $0.replacingOccurrences(of: "x", with: " × ")) },
                      notes: [t("Editor.ResolutionHint"), fixedSizeLost ? t("Editor.ResolutionFixedNote") : nil])
            if node.resolution == "FitToWindow" {
                // Read as the session reads it: anything but "false" follows the window.
                toggleRow(t("Editor.Field.AutomaticResize"), node, "AutomaticResize", "InheritAutomaticResize",
                          fallback: true, isOn: { $0.trimmingCharacters(in: .whitespaces).lowercased() != "false" })
            }
        }
    }

    /// The fixed sizes mRemoteNG offers (its RDPResolutions enum, without the "Res").
    private static let fixedResolutions = [
        "800x600", "1024x768", "1152x864", "1280x800", "1280x1024", "1366x768", "1440x900",
        "1600x900", "1600x1200", "1680x1050", "1920x1080", "1920x1200", "2048x1536",
        "2560x1440", "2560x1600", "2560x2048", "3840x2160",
    ]

    @ViewBuilder private func localPage(_ node: MRNGNode) -> some View {
        Section {
            // mRemoteNG's RedirectSound; DoNotPlay is its default too.
            pickerRow(t("Editor.Field.RedirectSound"), node, "RedirectSound", "InheritRedirectSound",
                      fallback: "DoNotPlay",
                      options: [PickerOption("BringToThisComputer", t("Editor.Sound.BringToThisComputer")),
                                PickerOption("LeaveAtRemoteComputer", t("Editor.Sound.LeaveAtRemoteComputer")),
                                PickerOption("DoNotPlay", t("Editor.Sound.DoNotPlay"))])
            // mRemoteNG's own RedirectDiskDrives: on Windows it exposes every local drive,
            // here it shares only the folder picked below or in Settings. Same attribute
            // either way, so the file still round-trips; 2.6 writes it as a boolean, 2.8 as
            // the RDPDiskDrives enum.
            // The folder that would be shared is said under the switch while it is off, and
            // under the folder's own row once there is one.
            toggleRow(t("Editor.Field.RedirectDiskDrives"), node, "RedirectDiskDrives", "InheritRedirectDiskDrives",
                      notes: node.redirectDiskDrives ? [] : [sharedFolderHint(node)],
                      isOn: { ["true", "All", "Local", "Custom"].contains($0) })
            if node.redirectDiskDrives {
                row(t("Editor.Field.SharedFolder"), node, "InheritRedirectDiskDrivesCustom",
                    notes: [sharedFolderHint(node)]) {
                    HStack(spacing: 6) {
                        Text(sharedFolderLabel(node))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: 220, alignment: .trailing)
                        Button(t("Settings.SharedFolderChoose")) { chooseSharedFolder(node) }
                        if !(node.attributes["RedirectDiskDrivesCustom"] ?? "").isEmpty {
                            Button(t("Settings.SharedFolderClear")) {
                                node.attributes["RedirectDiskDrivesCustom"] = ""
                                model.markDirty()
                            }
                        }
                    }
                }
            }
        }
    }

    private func chooseSharedFolder(_ node: MRNGNode) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = t("Settings.SharedFolderChoose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        node.attributes["RedirectDiskDrivesCustom"] = url.path
        node.attributes["InheritRedirectDiskDrivesCustom"] = "false"
        // 2.8 spells "share a custom location" as this enum value; keep the two attributes
        // consistent so mRemoteNG reads it the same way.
        node.attributes["RedirectDiskDrives"] = "Custom"
        node.attributes["InheritRedirectDiskDrives"] = "false"
        model.markDirty()
    }

    /// mRemoteNG's RD Gateway attributes, every one inheritable like on Windows, so a gateway
    /// set once on a folder serves every connection under it.
    @ViewBuilder private func gatewayPage(_ node: MRNGNode) -> some View {
        let used = node.gatewayUsageMethod != "Never"
        let ownCredentials = used && node.gatewayUseConnectionCredentials != "Yes"
        Section {
            pickerRow(t("Editor.Field.GatewayUsage"), node, "RDGatewayUsageMethod", "InheritRDGatewayUsageMethod",
                      fallback: "Never",
                      options: [PickerOption("Never", t("Editor.Gateway.Never")),
                                PickerOption("Always", t("Editor.Gateway.Always")),
                                PickerOption("Detect", t("Editor.Gateway.Detect"))],
                      notes: [t("Editor.GatewayHint")])
            if used {
                textRow(t("Editor.Field.GatewayHost"), node, "RDGatewayHostname", "InheritRDGatewayHostname")
                pickerRow(t("Editor.Field.GatewayCredentials"), node,
                          "RDGatewayUseConnectionCredentials", "InheritRDGatewayUseConnectionCredentials",
                          fallback: "Yes",
                          options: [PickerOption("Yes", t("Editor.Gateway.SameCredentials")),
                                    // Its own from the file and its own from 1Password are one
                                    // choice here; the source below tells them apart.
                                    PickerOption(gatewayOwnMode(node), t("Editor.Gateway.SeparateCredentials"))])
            }
            if ownCredentials {
                gatewaySourceRow(node)
                if node.gatewayUsesOnePassword { itemRow(node, .gateway) }
                textRow(t("Editor.Field.Username"), node, "RDGatewayUsername", "InheritRDGatewayUsername")
                textRow(t("Editor.Field.Domain"), node, "RDGatewayDomain", "InheritRDGatewayDomain")
                if !node.gatewayUsesOnePassword { gatewayPasswordRow(node) }
            }
        }
    }

    /// mRemoteNG's VNC attributes this app uses. The rest (compression, the proxy and its
    /// settings) stay in the file as they are and are not shown.
    @ViewBuilder private func vncPage(_ node: MRNGNode) -> some View {
        Section {
            pickerRow(t("Editor.Field.VNCSmartSizeMode"), node, "VNCSmartSizeMode", "InheritVNCSmartSizeMode",
                      fallback: VNCScaling.aspect.rawValue,
                      options: [PickerOption(VNCScaling.aspect.rawValue, t("Editor.VNC.SmartSAspect")),
                                PickerOption(VNCScaling.free.rawValue, t("Editor.VNC.SmartSFree")),
                                PickerOption(VNCScaling.none.rawValue, t("Editor.VNC.SmartSNo"))],
                      notes: [t("Editor.VNC.ScalingHint")])
            pickerRow(t("Editor.Field.VNCColors"), node, "VNCColors", "InheritVNCColors",
                      fallback: "ColNormal",
                      options: [PickerOption("ColNormal", t("Editor.VNC.ColNormal")),
                                PickerOption("Col8Bit", t("Editor.VNC.Col8Bit"))])
            pickerRow(t("Editor.Field.VNCEncoding"), node, "VNCEncoding", "InheritVNCEncoding",
                      fallback: VNCEncoding.hextile.rawValue,
                      options: VNCEncoding.allCases.map { PickerOption($0.rawValue, Self.vncEncodingNames[$0] ?? $0.rawValue) },
                      notes: [t("Editor.VNC.EncodingHint")])
            toggleRow(t("Context.VNCViewOnly"), node, "VNCViewOnly", "InheritVNCViewOnly")
        }
    }

    /// The encodings by the names mRemoteNG shows them under.
    private static let vncEncodingNames: [VNCEncoding: String] = [
        .raw: "Raw", .rre: "RRE", .corre: "CoRRE", .hextile: "Hextile", .zlib: "Zlib",
        .tight: "Tight", .zlibHex: "ZlibHex", .zrle: "ZRLE",
    ]

    /// Every attribute the file has for the node, for what the pages do not show. Read-only,
    /// and the passwords stay hidden: what is stored for them is the encrypted text anyway.
    @ViewBuilder private func advancedPage(_ node: MRNGNode) -> some View {
        let keys = node.attributes.keys.sorted()
        let query = attributeFilter.trimmingCharacters(in: .whitespaces)
        let shown = query.isEmpty ? keys : keys.filter {
            $0.localizedCaseInsensitiveContains(query) || advancedValue(node, $0).localizedCaseInsensitiveContains(query)
        }
        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("", text: $attributeFilter,
                              prompt: Text(String(format: t("Editor.AdvancedSearch"), keys.count)))
                        .textFieldStyle(.plain)
                        .labelsHidden()
                    if !attributeFilter.isEmpty {
                        Button { attributeFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                captions([t("Editor.AdvancedNote")])
            }
        }
        Section {
            if shown.isEmpty {
                Text(verbatim: "—").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown, id: \.self) { key in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(key)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(width: 230, alignment: .leading)
                            Text(advancedValue(node, key))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .font(.system(.callout, design: .monospaced))
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func advancedValue(_ node: MRNGNode, _ key: String) -> String {
        let value = node.attributes[key] ?? ""
        let secret = key.hasSuffix("Password") && !key.hasPrefix("Inherit")
        return secret && !value.isEmpty ? "••••••••" : value
    }

    // MARK: - Rows

    struct PickerOption: Hashable {
        let value: String
        let label: String
        init(_ value: String, _ label: String) { self.value = value; self.label = label }
    }

    /// A row whose value can come from a folder: the folder is named under the row, the
    /// control is greyed while it does, and the chain at the end switches between the two.
    /// `fills` for a text field, which runs from the page's label column to the chain; `notes`
    /// is the row's small print, under it.
    private func row<Control: View>(_ label: String, _ node: MRNGNode, _ inheritKey: String,
                                    fills: Bool = false, notes: [String?] = [],
                                    disablesControl: Bool = true,
                                    onInheritChange: (() -> Void)? = nil,
                                    @ViewBuilder control: () -> Control) -> some View {
        let from = node.inheritSource(inheritKey)
        let content = control()
        return EditorRowLayout(label: label, inheritedFrom: from?.name,
                               chain: chain(node, inheritKey, onInheritChange), fills: fills) {
            content.disabled(disablesControl && from != nil)
        } notes: {
            captions(notes)
        }
    }

    /// A row for a value mRemoteNG never inherits: the name, the host, the jump host.
    private func plainRow<Control: View>(_ label: String, fills: Bool = false, notes: [String?] = [],
                                         @ViewBuilder control: () -> Control) -> some View {
        let content = control()
        return EditorRowLayout(label: label, inheritedFrom: nil, chain: nil, fills: fills) {
            content
        } notes: {
            captions(notes)
        }
    }

    /// The chain of a row, or nil at the top of the tree, where there is nothing to inherit
    /// from. It only flips the flag: the node's own value stays as it was, so handing a row
    /// back to the folder and taking it again brings the same value back.
    private func chain(_ node: MRNGNode, _ inheritKey: String, _ onChange: (() -> Void)?) -> InheritChain? {
        guard let parent = node.parent else { return nil }
        let inheriting = node.inherits(inheritKey)
        return InheritChain(inheriting: inheriting, folder: node.inheritSource(inheritKey)?.name ?? parent.name) {
            node.attributes[inheritKey] = inheriting ? "false" : "true"
            model.markDirty()
            onChange?()
        }
    }

    private func textRow(_ label: String, _ node: MRNGNode, _ key: String, _ inheritKey: String,
                         notes: [String?] = []) -> some View {
        row(label, node, inheritKey, fills: true, notes: notes) { textField(node, key, inheritKey) }
    }

    /// The folder's value while the node inherits it, the node's own otherwise. Typing
    /// writes the node's own and stops the inheritance. As wide as its row lets it be.
    private func textField(_ node: MRNGNode, _ key: String, _ inheritKey: String?) -> some View {
        TextField("", text: Binding(
            get: {
                if let inheritKey, node.inherits(inheritKey) {
                    return node.resolved(key, inheritKey: inheritKey) ?? ""
                }
                return node.attributes[key] ?? ""
            },
            set: { typed in
                // A single-line field, so a pasted line break has no meaning here — and for
                // the host it made a connection that silently went nowhere.
                node.attributes[key] = typed.contains(where: \.isNewline)
                    ? typed.components(separatedBy: .newlines).joined()
                    : typed
                if let inheritKey { node.attributes[inheritKey] = "false" }
                model.markDirty()
            }))
            .textFieldStyle(.roundedBorder)
            // A grouped form draws a field that has a label, even an empty one, as a labelled
            // row: the field in the right part of the row, its text aligned right.
            .labelsHidden()
    }

    /// A picker over an attribute that can be inherited, as wide as its longest choice, as in
    /// Settings. A value it has no label for — written by a newer mRemoteNG — is listed as it
    /// is rather than shown as nothing.
    private func pickerRow(_ label: String, _ node: MRNGNode, _ key: String, _ inheritKey: String,
                           fallback: String, options: [PickerOption], notes: [String?] = [],
                           pick: ((String) -> Void)? = nil) -> some View {
        let raw = (node.inherits(inheritKey) ? node.resolved(key, inheritKey: inheritKey) : node.attributes[key]) ?? ""
        let value = raw.isEmpty ? fallback : raw
        let all = options.contains { $0.value == value } ? options : options + [PickerOption(value, value)]
        return row(label, node, inheritKey, notes: notes) {
            Picker("", selection: Binding(
                get: { value },
                set: { picked in
                    if let pick { pick(picked); return }
                    node.attributes[key] = picked
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                })) {
                ForEach(all, id: \.self) { Text($0.label).tag($0.value) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
    }

    /// A switch over a boolean attribute, stored as the "true"/"false" strings mRemoteNG writes.
    private func toggleRow(_ label: String, _ node: MRNGNode, _ key: String, _ inheritKey: String,
                           fallback: Bool = false, notes: [String?] = [],
                           isOn: @escaping (String) -> Bool = { $0.trimmingCharacters(in: .whitespaces).lowercased() == "true" }) -> some View {
        row(label, node, inheritKey, notes: notes) {
            Toggle("", isOn: Binding(
                get: {
                    let raw = (node.inherits(inheritKey) ? node.resolved(key, inheritKey: inheritKey)
                                                         : node.attributes[key]) ?? ""
                    return raw.isEmpty ? fallback : isOn(raw)
                },
                set: { on in
                    node.attributes[key] = on ? "true" : "false"
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    /// The small print under a row: only what the row does not already say.
    @ViewBuilder private func captions(_ lines: [String?]) -> some View {
        let shown = lines.compactMap { $0 }.filter { !$0.isEmpty }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(shown, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The icon as a button that opens all of them at once, in a grid: a long menu of names
    /// hides what each one looks like.
    private func iconButton(_ node: MRNGNode) -> some View {
        let current = node.icon.isEmpty ? "mRemoteNG" : node.icon
        return Button { iconGridShown = true } label: {
            HStack(spacing: 6) {
                if let img = IconLibrary.image(current) {
                    Image(nsImage: img).resizable().interpolation(.none).frame(width: 16, height: 16)
                }
                Text(current)
            }
        }
        .popover(isPresented: $iconGridShown, arrowEdge: .bottom) {
            IconGrid(selected: current) { picked in
                node.attributes["Icon"] = picked
                node.attributes["InheritIcon"] = "false"
                model.markDirty()
                iconGridShown = false
            }
        }
    }

    // MARK: - Connection

    /// A protocol picked here. The port goes with it when it was the old protocol's
    /// default — a port someone chose stays — and the page says so under the rows.
    private func pickProtocol(_ node: MRNGNode, _ picked: String) {
        let old = node.protocolType
        let port = node.resolved("Port", inheritKey: "InheritPort") ?? ""
        let oldDefault = String(MRNGNode.defaultPort(for: old))
        let newDefault = String(MRNGNode.defaultPort(for: picked))
        portNote = nil
        if picked != old, port == oldDefault, newDefault != oldDefault {
            node.attributes["Port"] = newDefault
            node.attributes["InheritPort"] = "false"
            portNote = String(format: t("Editor.PortFollows"), port, newDefault, old)
        }
        node.attributes["Protocol"] = picked
        node.attributes["InheritProtocol"] = "false"
        model.markDirty()
    }

    private func isSSH(_ node: MRNGNode) -> Bool {
        node.protocolType == "SSH1" || node.protocolType == "SSH2"
    }

    /// Domain is for Windows sign-ins: RDP, VNC with Windows logon and the external tools.
    /// A folder can hold any of them.
    private func hasDomain(_ node: MRNGNode) -> Bool {
        node.isContainer || ["RDP", "VNC", "IntApp"].contains(node.protocolType)
    }

    /// Connections offered as this one's jump host: every ssh connection in the file except
    /// itself, and except any that would already have to be reached through it — choosing
    /// one of those closes a loop, and a loop has no first machine to dial.
    private func jumpCandidates(for node: MRNGNode) -> [MRNGNode] {
        guard let doc = model.doc else { return [] }
        return doc.allNodes()
            .filter { !$0.isContainer && isSSH($0) && $0 !== node }
            .filter { candidate in
                !candidate.jumpChain(resolve: { model.node(byID: $0) }).contains { $0 === node }
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Name plus host: two bastions are often named alike, and the address is what tells
    /// them apart.
    private func jumpCandidateLabel(_ node: MRNGNode) -> String {
        node.hostname.isEmpty ? node.name : "\(node.name) — \(node.hostname)"
    }

    private func jumpBinding(_ node: MRNGNode) -> Binding<String> {
        Binding(
            get: { node.jumpConnectionID },
            set: { value in
                // Cleared means the attribute goes away rather than being written empty, so
                // a file that never used a jump host still saves exactly as it loaded.
                if value.isEmpty { node.attributes.removeValue(forKey: MRNGNode.jumpConnectionAttribute) }
                else { node.attributes[MRNGNode.jumpConnectionAttribute] = value }
                model.markDirty()
            })
    }

    /// Spell the whole route out. A chain of two is easy to build and hard to picture, and
    /// a jump host whose connection was deleted silently leaves this one direct — which the
    /// caption is the only place to notice.
    private func jumpHint(_ node: MRNGNode) -> String {
        let chain = node.jumpChain(resolve: { model.node(byID: $0) })
        guard !chain.isEmpty else {
            return node.jumpConnectionID.isEmpty ? t("Editor.JumpHostNone") : t("Editor.JumpHostMissing")
        }
        let route = (chain.map(\.name) + [node.name]).joined(separator: " → ")
        return String(format: t("Editor.JumpHostChain"), route)
    }

    // MARK: - Local resources

    /// The folder actually in effect for this node: its own (or inherited) value first,
    /// otherwise the app-wide fallback from Settings.
    private func sharedFolderLabel(_ node: MRNGNode) -> String {
        let own = node.redirectDiskDrivesCustom
        if !own.isEmpty { return (own as NSString).abbreviatingWithTildeInPath }
        return t("Settings.SharedFolderNone")
    }

    /// Caption under the switch: name the folder that would really be shared, so turning
    /// this on never looks like it exposes the whole Mac.
    private func sharedFolderHint(_ node: MRNGNode) -> String {
        let own = node.redirectDiskDrivesCustom
        let fallback = UserDefaults.standard.string(forKey: "sharedFolderPath") ?? ""
        let effective = own.isEmpty ? fallback : own
        if effective.isEmpty { return t("Editor.RedirectDiskDrivesNoFolder") }
        let shown = (effective as NSString).abbreviatingWithTildeInPath
        return own.isEmpty
            ? String(format: t("Editor.RedirectDiskDrivesFallback"), shown)
            : String(format: t("Editor.RedirectDiskDrivesFolder"), shown)
    }

    // MARK: - Credentials

    /// The field starts where the page's other fields do; the buttons after it make it the
    /// shorter one.
    private func passwordRow(_ node: MRNGNode) -> some View {
        let inheriting = node.inherits("InheritPassword")
        // Not greyed as a whole: an inherited password can still be shown and copied.
        return row(t("Editor.Field.Password"), node, "InheritPassword", fills: true, disablesControl: false,
                   onInheritChange: { loadPasswords(node) }) {
            HStack(spacing: 4) {
                Group {
                    if passwordRevealed {
                        TextField("", text: $passwordPlain)
                    } else {
                        SecureField("", text: $passwordPlain)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .disabled(inheriting)
                .onChange(of: passwordPlain) { _, typed in
                    // Only what was typed or pasted. Filling the field from the file, and a
                    // password that comes from a folder, leave the node's own as it is —
                    // including one that does not decrypt, which would be written back empty.
                    guard !node.inherits("InheritPassword"),
                          typed != model.decryptedPassword(for: node) else { return }
                    // Encryption failing would leave `sealed` nil; keep whatever is stored
                    // rather than replacing a good password with an empty attribute.
                    guard let sealed = typed.isEmpty ? "" : model.encrypt(typed) else { return }
                    node.attributes["Password"] = sealed
                    node.attributes["InheritPassword"] = "false"
                    model.markDirty()
                }
                Button {
                    passwordRevealed.toggle()
                } label: { Image(systemName: passwordRevealed ? "eye.slash" : "eye") }
                .buttonStyle(.borderless)
                .help(t(passwordRevealed ? "Editor.HidePassword" : "Editor.ShowPassword"))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(passwordPlain, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help(t("Editor.CopyPassword"))
                .disabled(passwordPlain.isEmpty)
                Button {
                    // Strip leading and trailing line breaks: password managers often copy
                    // one along, which silently makes the password wrong (STATUS_LOGON_FAILURE).
                    if let s = NSPasteboard.general.string(forType: .string) {
                        passwordPlain = s.trimmingCharacters(in: .newlines)
                    }
                } label: { Image(systemName: "doc.on.clipboard") }
                .buttonStyle(.borderless)
                .help(t("Editor.PastePassword"))
                .disabled(inheriting)
            }
        }
    }

    private func gatewayPasswordRow(_ node: MRNGNode) -> some View {
        row(t("Editor.Field.Password"), node, "InheritRDGatewayPassword", fills: true,
            onInheritChange: { loadPasswords(node) }) {
            SecureField("", text: $gatewayPasswordPlain)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onChange(of: gatewayPasswordPlain) { _, typed in
                    // Same rules as the connection password: no write while inheriting or
                    // while the field is only being filled, and keep what is stored if
                    // encryption fails.
                    guard !node.inherits("InheritRDGatewayPassword"),
                          typed != model.decryptedGatewayPassword(for: node) else { return }
                    guard let sealed = typed.isEmpty ? "" : model.encrypt(typed) else { return }
                    node.attributes["RDGatewayPassword"] = sealed
                    node.attributes["InheritRDGatewayPassword"] = "false"
                    model.markDirty()
                }
        }
    }

    // MARK: - 1Password

    /// The two places with credentials of their own, and the attributes each keeps them in.
    private enum ItemSlot {
        case connection, gateway
        var reference: String { self == .connection ? "UserViaAPI" : "RDGatewayUserViaAPI" }
        var provider: String { self == .connection ? "ExternalCredentialProvider" : "RDGatewayExternalCredentialProvider" }
        var storedPassword: String { self == .connection ? "Password" : "RDGatewayPassword" }
        func inherit(_ key: String) -> String { "Inherit" + key }
    }

    /// Where the credentials come from. A provider this app does not use, set in mRemoteNG, is
    /// shown by its name and left alone unless another source is picked.
    private func sourceRow(_ node: MRNGNode, _ slot: ItemSlot, current: String,
                           pick: @escaping (String) -> Void) -> some View {
        let known = ["None", OnePasswordReference.providerName]
        let shown = known.first { $0.caseInsensitiveCompare(current) == .orderedSame } ?? current
        return row(t("Editor.Field.Source"), node, slot.inherit(slot.provider)) {
            Picker("", selection: Binding(get: { shown }, set: { pick($0) })) {
                Text(t("Editor.Source.File")).tag("None")
                Text(verbatim: "1Password").tag(OnePasswordReference.providerName)
                if !known.contains(shown) { Text(shown).tag(shown) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    /// For the gateway, mRemoteNG splits it in two: the mode says that a provider is used and
    /// the provider says which. One source here, so both are set together.
    private func gatewaySourceRow(_ node: MRNGNode) -> some View {
        let viaProvider = node.gatewayUseConnectionCredentials == MRNGNode.gatewayProviderMode
        return sourceRow(node, .gateway, current: viaProvider ? node.gatewayCredentialProvider : "None") { picked in
            if picked == "None" {
                node.attributes["RDGatewayUseConnectionCredentials"] = "No"
            } else {
                node.attributes["RDGatewayUseConnectionCredentials"] = MRNGNode.gatewayProviderMode
                node.attributes["RDGatewayExternalCredentialProvider"] = picked
                node.attributes["InheritRDGatewayExternalCredentialProvider"] = "false"
            }
            node.attributes["InheritRDGatewayUseConnectionCredentials"] = "false"
            model.markDirty()
        }
    }

    /// The value "its own" stands for in the gateway's picker: the one it has, so that opening
    /// the picker does not move a gateway off its provider.
    private func gatewayOwnMode(_ node: MRNGNode) -> String {
        let mode = node.gatewayUseConnectionCredentials
        return mode == MRNGNode.gatewayProviderMode ? mode : "No"
    }

    private func itemRow(_ node: MRNGNode, _ slot: ItemSlot) -> some View {
        let key = slot.reference, inheritKey = slot.inherit(slot.reference)
        let inheriting = node.inherits(inheritKey)
        return OnePasswordItemRow(
            reference: Binding(
                get: { inheriting ? (node.resolved(key, inheritKey: inheritKey) ?? "") : (node.attributes[key] ?? "") },
                set: { typed in
                    node.attributes[key] = Self.reference(from: typed, replacing: node.attributes[key] ?? "")
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                }),
            inheritedFrom: node.inheritSource(inheritKey)?.name,
            chain: chain(node, inheritKey, nil)) {
            onePasswordNotes(node, slot)
        }
    }

    /// What is typed stays as typed. What is pasted may be 1Password's Copy Secret Reference,
    /// which goes one step too far and names a field: that step comes off.
    private static func reference(from typed: String, replacing old: String) -> String {
        let line = typed.components(separatedBy: .newlines).joined()
        guard line.count > old.count + 5, let pasted = OnePasswordReference(pasted: line) else { return line }
        return pasted.text
    }

    /// Under the Item row of a 1Password source: what the other fields are for, and the
    /// password that stayed behind in the file.
    @ViewBuilder private func onePasswordNotes(_ node: MRNGNode, _ slot: ItemSlot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("Editor.OnePasswordHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !(node.attributes[slot.storedPassword] ?? "").isEmpty {
                HStack(spacing: 8) {
                    Text(t("Editor.StoredPassword"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(t("Editor.StoredPasswordDelete")) {
                        node.attributes[slot.storedPassword] = ""
                        model.markDirty()
                        loadPasswords(node)
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let node { breadcrumb(node) }
            Spacer(minLength: 10)
            Button(t("Editor.Discard")) { discard() }
                .keyboardShortcut(.cancelAction)
            Button(t("Editor.ApplyClose")) { apply() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Where the node sits in the tree: the folders it can inherit from, then its name.
    private func breadcrumb(_ node: MRNGNode) -> some View {
        var folders: [String] = []
        var up = node.parent
        while let folder = up {
            folders.insert(folder.name, at: 0)
            up = folder.parent
        }
        let path = folders.map { $0 + " › " }.joined()
        return (Text(path).foregroundStyle(.secondary) + Text(node.name).fontWeight(.medium))
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.head)
            .help((folders + [node.name]).joined(separator: " › "))
    }

    // MARK: - Lifecycle

    private func load() {
        guard let node else { return }
        snapshot = node.attributes
        dirtyAtOpen = model.dirty
        savesAtOpen = model.saveCount
        loadPasswords(node)
    }

    /// The password fields, as the node resolves them now: through the folders while it
    /// inherits them.
    private func loadPasswords(_ node: MRNGNode) {
        passwordPlain = model.decryptedPassword(for: node)
        gatewayPasswordPlain = model.decryptedGatewayPassword(for: node)
    }

    private func discard() {
        if model.discardNewConnection(nodeID) {
            model.editorVisible = false
            return
        }
        if let node {
            node.attributes = snapshot
            // Clean again only if it was clean at opening and nothing was written since:
            // a save in between put the edits being discarded into the file.
            model.dirty = dirtyAtOpen || model.saveCount != savesAtOpen
            model.treeVersion &+= 1
        }
        model.editorVisible = false
    }

    private func apply() {
        // Changes are already in node.attributes (live binding); we just close.
        model.editorVisible = false
    }
}

// MARK: - Inheritance

extension MRNGNode {
    /// Whether the value behind `inheritKey` comes from a folder above. At the top of the
    /// tree there is nothing to inherit from, whatever the flag says — `resolved` reads it
    /// the same way.
    func inherits(_ inheritKey: String) -> Bool {
        parent != nil && attributes[inheritKey] == "true"
    }

    /// The folder an inherited value comes from: up the tree for as long as each folder
    /// inherits it too, the walk `resolved` makes. Nil when the node has its own.
    func inheritSource(_ inheritKey: String) -> MRNGNode? {
        guard inherits(inheritKey), var folder = parent else { return nil }
        while folder.attributes[inheritKey] == "true", let up = folder.parent { folder = up }
        return folder
    }
}

extension EnvironmentValues {
    /// How wide the labels of a page's text-field rows are drawn: as wide as the longest of
    /// them, so that every field of the page starts in the same place.
    @Entry var editorLabelColumn: CGFloat = 0
    /// Whether the rows of a page end in a chain or room for one. Not for a node at the top
    /// of the tree, which has nothing to inherit from.
    @Entry var editorChainColumn = true
}

extension View {
    /// Starts the text fields of the editor rows inside after the longest of these labels,
    /// measured in the font a form row draws them in.
    func editorFieldLabels(_ labels: [String]) -> some View {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let widest = labels.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        return environment(\.editorLabelColumn, widest)
    }
}

extension VerticalAlignment {
    private enum EditorFirstLine: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }

    /// The middle of a row's first line. A control of more than one line marks its first one
    /// (the Item field, with Choose and Check under it), and the label and the chain stay
    /// level with that.
    static let editorFirstLine = VerticalAlignment(EditorFirstLine.self)
}

/// One row of an editor page: the label, then the control, then the chain or room for one,
/// so that the controls of a page line up on the right. A text field takes the rest of the
/// row after the page's label column; any other control keeps its own size, on the right.
/// Under the row, the folder an inherited value comes from, then the row's small print.
struct EditorRowLayout<Control: View, Notes: View>: View {
    let label: String
    let inheritedFrom: String?
    let chain: InheritChain?
    /// The control is a text field, drawn from the label column to the chain.
    let fills: Bool
    let control: Control
    let notes: Notes

    @Environment(\.editorLabelColumn) private var labelColumn
    @Environment(\.editorChainColumn) private var chainColumn

    init(label: String, inheritedFrom: String?, chain: InheritChain?, fills: Bool = false,
         @ViewBuilder control: () -> Control, @ViewBuilder notes: () -> Notes) {
        self.label = label
        self.inheritedFrom = inheritedFrom
        self.chain = chain
        self.fills = fills
        self.control = control()
        self.notes = notes()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .editorFirstLine, spacing: 10) {
                    if fills {
                        // Never narrower than its text, should a label measure short.
                        Text(label)
                            .fixedSize()
                            .frame(minWidth: labelColumn, alignment: .leading)
                        control
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(label)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        control
                    }
                    if let chain {
                        chain
                    } else if chainColumn {
                        Color.clear.frame(width: InheritChain.width, height: 1)
                    }
                }
                if let inheritedFrom {
                    Text(String(format: t("Editor.InheritedFrom"), inheritedFrom))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            notes
        }
    }
}

/// The chain at the end of a row whose value can come from a folder, filled while it does.
/// A click gives the row a value of its own, or hands it back to the folder.
struct InheritChain: View {
    static let width: CGFloat = 24

    let inheriting: Bool
    /// The folder the value comes from while inheriting; otherwise the parent, which it
    /// would come from.
    let folder: String
    /// The smaller one of the panel under the tree.
    let compact: Bool
    let toggle: () -> Void

    @State private var hovering = false

    init(inheriting: Bool, folder: String, compact: Bool = false, toggle: @escaping () -> Void) {
        self.inheriting = inheriting
        self.folder = folder
        self.compact = compact
        self.toggle = toggle
    }

    var body: some View {
        let help = String(format: t(inheriting ? "Editor.Chain.Inherited" : "Editor.Chain.Own"), folder)
        Button(action: toggle) {
            Image(systemName: "link")
                .font(.system(size: compact ? 10 : 12, weight: .semibold))
                .foregroundStyle(inheriting ? Color.accentColor : Color.secondary.opacity(hovering ? 1 : 0.55))
                .frame(width: compact ? 20 : Self.width, height: compact ? 18 : 22)
                .background(
                    RoundedRectangle(cornerRadius: compact ? 5 : 6)
                        .fill(inheriting ? Color.accentColor.opacity(0.15)
                                         : (hovering ? Color.primary.opacity(0.07) : Color.clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A page in the sidebar: its symbol on a coloured square, as System Settings draws them.
/// The connection editor and Settings both list their pages this way.
struct SidebarPageButton: View {
    let symbol: String
    let tint: Color
    let label: String
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(tint, in: RoundedRectangle(cornerRadius: 5))
                Text(label)
                    .lineLimit(1)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? Color.accentColor : (hovering ? Color.primary.opacity(0.06) : Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A heading over a group of sidebar pages, such as the protocol they are for.
struct SidebarHeading: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 3)
    }
}

/// Every icon of the set at once, each with its name.
private struct IconGrid: View {
    let selected: String
    let pick: (String) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 6), spacing: 2) {
            ForEach(IconLibrary.names, id: \.self) { name in
                IconCell(name: name, selected: name == selected) { pick(name) }
            }
        }
        .padding(8)
        .frame(width: 410)
    }
}

private struct IconCell: View {
    let name: String
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                if let img = IconLibrary.image(name) {
                    // The set is drawn at 16 points: doubled pixel for pixel, not blurred.
                    Image(nsImage: img).resizable().interpolation(.none).frame(width: 32, height: 32)
                }
                Text(name)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.top, 6)
            .padding(.bottom, 4)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(selected ? Color.accentColor.opacity(0.18)
                                   : (hovering ? Color.primary.opacity(0.06) : Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(name)
    }
}
