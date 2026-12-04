// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRNGCore

/// Royal TSX-style modal editor: categories on the left, form on the right,
/// Discard / Apply&Close buttons at the bottom of the window.
struct EditorSheet: View {
    @EnvironmentObject var model: AppModel
    let nodeID: String

    enum Category: String, CaseIterable, Identifiable {
        case general, connection, credentials, appearance, advanced
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: return "doc.text"
            case .connection: return "network"
            case .credentials: return "key"
            case .appearance: return "paintpalette"
            case .advanced: return "slider.horizontal.3"
            }
        }
        var localizedName: String {
            switch self {
            case .general:    return t("Editor.Category.General")
            case .connection: return t("Editor.Category.Connection")
            case .credentials: return t("Editor.Category.Credentials")
            case .appearance: return t("Editor.Category.Appearance")
            case .advanced:   return t("Editor.Category.Advanced")
            }
        }
    }

    @State private var selectedCategory: Category = .general
    /// Snapshot taken on open; used by the Discard button.
    @State private var snapshot: [String: String] = [:]
    @State private var passwordPlain: String = ""
    @State private var passwordRevealed: Bool = false
    @State private var originalPasswordPlain: String = ""
    @State private var dirtyAtOpen: Bool = false
    @State private var gatewayPasswordPlain: String = ""

    private let protocols = ["RDP", "SSH2", "SSH1", "Telnet", "VNC", "HTTP", "HTTPS", "IntApp"]

    private var node: MRNGNode? { model.node(byID: nodeID) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                categoryList
                    .frame(width: 200)
                    .background(Color(NSColor.windowBackgroundColor).opacity(0.5))
                Divider()
                formArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 480, idealHeight: 560)
        .onAppear(perform: load)
    }

    // MARK: - Header

    @ViewBuilder private var header: some View {
        if let node {
            HStack(spacing: 10) {
                NodeIconView(node: node).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.isContainer ? t("Editor.FolderSettings") : t("Editor.ConnectionSettings"))
                        .font(.headline)
                    Text(node.name)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    // MARK: - Category list

    @ViewBuilder private var categoryList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Category.allCases) { cat in
                Button {
                    selectedCategory = cat
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: cat.symbol).frame(width: 16)
                        Text(cat.localizedName)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(selectedCategory == cat ? Color.accentColor.opacity(0.20) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 6)
            }
            Spacer()
        }
        .padding(.vertical, 8)
    }

    // MARK: - Form

    @ViewBuilder private var formArea: some View {
        if let node {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selectedCategory {
                    case .general:    generalSection(node)
                    case .connection: connectionSection(node)
                    case .credentials: credentialsSection(node)
                    case .appearance: appearanceSection(node)
                    case .advanced:   advancedSection(node)
                    }
                    Spacer(minLength: 0)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func generalSection(_ node: MRNGNode) -> some View {
        sectionTitle(t("Editor.Category.General"))
        field(t("Editor.Field.Name"), attr(node, "Name"))
        field(t("Editor.Field.Description"), attr(node, "Descr", inherit: "InheritDescription"))
        if !node.isContainer {
            HStack {
                label(t("Editor.Field.Icon"))
                Picker("", selection: attr(node, "Icon", inherit: "InheritIcon")) {
                    ForEach(IconLibrary.names, id: \.self) { n in
                        HStack {
                            if let img = IconLibrary.image(n) {
                                Image(nsImage: img).resizable().frame(width: 14, height: 14)
                            }
                            Text(n)
                        }.tag(n)
                    }
                }.labelsHidden()
                Spacer()
            }
        }
        if node.isContainer {
            Text(String(format: t("Editor.ItemsCount"), node.children.count)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func connectionSection(_ node: MRNGNode) -> some View {
        if node.isContainer {
            Text(t("Editor.ContainerNote")).foregroundStyle(.secondary)
        }
        sectionTitle(t("Editor.Category.Connection"))
        HStack {
            label(t("Editor.Field.Protocol"))
            Picker("", selection: attr(node, "Protocol", inherit: "InheritProtocol")) {
                ForEach(protocols, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 140)
            label(t("Editor.Field.Port")).frame(width: 40, alignment: .trailing)
            TextField("", text: attr(node, "Port", inherit: "InheritPort"))
                .textFieldStyle(.roundedBorder).frame(width: 80)
            Spacer()
        }
        field(t("Editor.Field.Host"), attr(node, "Hostname"))
        if node.protocolType == "IntApp" {
            // mRemoteNG's ExtApp: the External Tool (Settings › Tools) to run, by name.
            inheritablePicker(t("Editor.Field.ExternalApp"), node, "ExtApp", "InheritExtApp", fallback: "",
                              options: [PickerOption("", t("Editor.ExternalAppNone"))]
                                + model.externalTools.map { PickerOption($0.name, $0.name) })
            Text(t("Editor.ExternalAppHint")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if isSSH(node) {
            HStack(spacing: 8) {
                label(t("Editor.Field.JumpHost"))
                Picker("", selection: jumpBinding(node)) {
                    Text(t("Editor.JumpHost.Direct")).tag("")
                    ForEach(jumpCandidates(for: node), id: \.id) { candidate in
                        Text(jumpCandidateLabel(candidate)).tag(candidate.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 420)
                Spacer()
            }
            Text(jumpHint(node)).font(.caption).foregroundStyle(.secondary)
        }
        field(t("Editor.Field.Panel"), attr(node, "Panel", inherit: "InheritPanel"))
        // mRemoteNG's own RedirectDiskDrives: on Windows it exposes every local drive,
        // here it shares only the folder picked in Settings. Same attribute either way,
        // so the file still round-trips.
        HStack(spacing: 8) {
            label(t("Editor.Field.RedirectDiskDrives"))
            Toggle("", isOn: boolAttr(node, "RedirectDiskDrives", inherit: "InheritRedirectDiskDrives"))
                .labelsHidden()
                .disabled(node.attributes["InheritRedirectDiskDrives"] == "true")
            inheritToggle(node, "RedirectDiskDrives", "InheritRedirectDiskDrives")
            Spacer()
        }
        if node.redirectDiskDrives {
            HStack(spacing: 8) {
                label(t("Editor.Field.SharedFolder"))
                Text(sharedFolderLabel(node))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Button(t("Settings.SharedFolderChoose")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = t("Settings.SharedFolderChoose")
                    if panel.runModal() == .OK, let url = panel.url {
                        node.attributes["RedirectDiskDrivesCustom"] = url.path
                        node.attributes["InheritRedirectDiskDrivesCustom"] = "false"
                        // 2.8 spells "share a custom location" as this enum value; keep the
                        // two attributes consistent so mRemoteNG reads it the same way.
                        node.attributes["RedirectDiskDrives"] = "Custom"
                        node.attributes["InheritRedirectDiskDrives"] = "false"
                        model.markDirty()
                    }
                }
                if !node.attributes["RedirectDiskDrivesCustom", default: ""].isEmpty {
                    Button(t("Settings.SharedFolderClear")) {
                        node.attributes["RedirectDiskDrivesCustom"] = ""
                        model.markDirty()
                    }
                }
                inheritToggle(node, "RedirectDiskDrivesCustom", "InheritRedirectDiskDrivesCustom")
                Spacer()
            }
        }
        Text(sharedFolderHint(node)).font(.caption).foregroundStyle(.secondary)
        // Folders too: that is where settings shared by many connections are set.
        if node.isContainer || node.protocolType == "RDP" {
            // mRemoteNG's RedirectSound, inheritable; DoNotPlay is its default too.
            inheritablePicker(t("Editor.Field.RedirectSound"), node, "RedirectSound", "InheritRedirectSound",
                              fallback: "DoNotPlay",
                              options: [PickerOption("BringToThisComputer", t("Editor.Sound.BringToThisComputer")),
                                        PickerOption("LeaveAtRemoteComputer", t("Editor.Sound.LeaveAtRemoteComputer")),
                                        PickerOption("DoNotPlay", t("Editor.Sound.DoNotPlay"))])
            displaySection(node)
            gatewaySection(node)
        }
        if node.isContainer || node.protocolType == "VNC" {
            vncSection(node)
        }
    }

    /// mRemoteNG's VNC attributes this app uses, each inheritable as on Windows. The rest
    /// (compression, the proxy and its settings) stay in the file as they are and are not
    /// shown.
    @ViewBuilder private func vncSection(_ node: MRNGNode) -> some View {
        Divider().padding(.vertical, 4)
        sectionTitle(t("Editor.VNC"))
        inheritablePicker(t("Editor.Field.VNCAuthMode"), node, "VNCAuthMode", "InheritVNCAuthMode",
                          fallback: VNCLogon.vnc.rawValue,
                          options: [PickerOption(VNCLogon.vnc.rawValue, t("Editor.VNC.AuthVNC")),
                                    PickerOption(VNCLogon.windows.rawValue, t("Editor.VNC.AuthWin"))])
        Text(t("Editor.VNC.AuthHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        inheritablePicker(t("Editor.Field.VNCSmartSizeMode"), node, "VNCSmartSizeMode", "InheritVNCSmartSizeMode",
                          fallback: VNCScaling.aspect.rawValue,
                          options: [PickerOption(VNCScaling.aspect.rawValue, t("Editor.VNC.SmartSAspect")),
                                    PickerOption(VNCScaling.free.rawValue, t("Editor.VNC.SmartSFree")),
                                    PickerOption(VNCScaling.none.rawValue, t("Editor.VNC.SmartSNo"))])
        Text(t("Editor.VNC.ScalingHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        inheritablePicker(t("Editor.Field.VNCColors"), node, "VNCColors", "InheritVNCColors",
                          fallback: "ColNormal",
                          options: [PickerOption("ColNormal", t("Editor.VNC.ColNormal")),
                                    PickerOption("Col8Bit", t("Editor.VNC.Col8Bit"))])
        inheritablePicker(t("Editor.Field.VNCEncoding"), node, "VNCEncoding", "InheritVNCEncoding",
                          fallback: VNCEncoding.hextile.rawValue,
                          options: VNCEncoding.allCases.map { PickerOption($0.rawValue, Self.vncEncodingNames[$0] ?? $0.rawValue) })
        Text(t("Editor.VNC.EncodingHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            label("")
            Toggle(t("Context.VNCViewOnly"), isOn: boolAttr(node, "VNCViewOnly", inherit: "InheritVNCViewOnly"))
                .disabled(node.attributes["InheritVNCViewOnly"] == "true")
            inheritToggle(node, "VNCViewOnly", "InheritVNCViewOnly")
            Spacer()
        }
    }

    /// The encodings by the names mRemoteNG shows them under.
    private static let vncEncodingNames: [VNCEncoding: String] = [
        .raw: "Raw", .rre: "RRE", .corre: "CoRRE", .hextile: "Hextile", .zlib: "Zlib",
        .tight: "Tight", .zlibHex: "ZlibHex", .zrle: "ZRLE",
    ]

    /// mRemoteNG's own Resolution and AutomaticResize, inheritable.
    @ViewBuilder private func displaySection(_ node: MRNGNode) -> some View {
        Divider().padding(.vertical, 4)
        sectionTitle(t("Editor.Display"))
        inheritablePicker(t("Editor.Field.Resolution"), node, "Resolution", "InheritResolution",
                          fallback: "FitToWindow",
                          options: [PickerOption("FitToWindow", t("Editor.Resolution.FitToWindow")),
                                    PickerOption("SmartSize", t("Editor.Resolution.SmartSize")),
                                    PickerOption("Fullscreen", t("Editor.Resolution.Fullscreen"))]
                            + Self.fixedResolutions.map { PickerOption("Res\($0)", $0.replacingOccurrences(of: "x", with: " × ")) })
        if node.resolution == "FitToWindow" {
            HStack(spacing: 8) {
                label("")
                Toggle(t("Editor.Field.AutomaticResize"),
                       isOn: boolAttr(node, "AutomaticResize", inherit: "InheritAutomaticResize"))
                    .disabled(node.attributes["InheritAutomaticResize"] == "true")
                inheritToggle(node, "AutomaticResize", "InheritAutomaticResize")
                Spacer()
            }
        }
        Text(t("Editor.ResolutionHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        // mRemoteNG 1.78, whose files these are, no longer has the fixed sizes: it reads one as
        // SmartSize, and that is what it saves.
        if node.resolution.hasPrefix("Res"), ["2.8", "2.9"].contains(model.doc?.confVersion ?? "") {
            Text(t("Editor.ResolutionFixedNote")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The fixed sizes mRemoteNG offers (its RDPResolutions enum, without the "Res").
    private static let fixedResolutions = [
        "800x600", "1024x768", "1152x864", "1280x800", "1280x1024", "1366x768", "1440x900",
        "1600x900", "1600x1200", "1680x1050", "1920x1080", "1920x1200", "2048x1536",
        "2560x1440", "2560x1600", "2560x2048", "3840x2160",
    ]

    /// mRemoteNG's RD Gateway attributes, every one inheritable like on Windows.
    @ViewBuilder private func gatewaySection(_ node: MRNGNode) -> some View {
        Divider().padding(.vertical, 4)
        sectionTitle(t("Editor.Gateway"))
        inheritablePicker(t("Editor.Field.GatewayUsage"), node,
                          "RDGatewayUsageMethod", "InheritRDGatewayUsageMethod", fallback: "Never",
                          options: [PickerOption("Never", t("Editor.Gateway.Never")),
                                    PickerOption("Always", t("Editor.Gateway.Always")),
                                    PickerOption("Detect", t("Editor.Gateway.Detect"))])
        if node.gatewayUsageMethod != "Never" {
            inheritableField(t("Editor.Field.GatewayHost"), node, "RDGatewayHostname", "InheritRDGatewayHostname")
            inheritablePicker(t("Editor.Field.GatewayCredentials"), node,
                              "RDGatewayUseConnectionCredentials", "InheritRDGatewayUseConnectionCredentials",
                              fallback: "Yes",
                              options: [PickerOption("Yes", t("Editor.Gateway.SameCredentials")),
                                        // Its own from the file and its own from 1Password are
                                        // one choice here; the source below tells them apart.
                                        PickerOption(gatewayOwnMode(node), t("Editor.Gateway.SeparateCredentials"))])
            if node.gatewayUseConnectionCredentials != "Yes" {
                gatewaySourceRow(node)
                if node.gatewayUsesOnePassword { itemRow(node, .gateway) }
                inheritableField(t("Editor.Field.Username"), node, "RDGatewayUsername", "InheritRDGatewayUsername")
                inheritableField(t("Editor.Field.Domain"), node, "RDGatewayDomain", "InheritRDGatewayDomain")
                if node.gatewayUsesOnePassword {
                    onePasswordNotes(node, .gateway)
                } else {
                    gatewayPasswordRow(node)
                }
            }
        }
        Text(t("Editor.GatewayHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func gatewayPasswordRow(_ node: MRNGNode) -> some View {
        let inheriting = node.attributes["InheritRDGatewayPassword"] == "true"
        HStack(spacing: 8) {
            label(t("Editor.Field.Password"))
            SecureField("", text: $gatewayPasswordPlain)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .disabled(inheriting)
                .onChange(of: gatewayPasswordPlain) { _, newValue in
                    // Same rules as the connection password: never write while inheriting,
                    // and keep what is stored if encryption fails.
                    guard node.attributes["InheritRDGatewayPassword"] != "true" else { return }
                    guard let sealed = newValue.isEmpty ? "" : model.encrypt(newValue) else { return }
                    node.attributes["RDGatewayPassword"] = sealed
                    node.attributes["InheritRDGatewayPassword"] = "false"
                    model.markDirty()
                }
            inheritToggle(node, "RDGatewayPassword", "InheritRDGatewayPassword") {
                gatewayPasswordPlain = model.decryptedGatewayPassword(for: node)
            }
            Spacer()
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
    @ViewBuilder private func sourceRow(_ node: MRNGNode, _ slot: ItemSlot, current: String,
                                        pick: @escaping (String) -> Void) -> some View {
        let known = ["None", OnePasswordReference.providerName]
        let shown = known.first { $0.caseInsensitiveCompare(current) == .orderedSame } ?? current
        HStack(spacing: 8) {
            label(t("Editor.Field.Source"))
            Picker("", selection: Binding(get: { shown }, set: { pick($0) })) {
                Text(t("Editor.Source.File")).tag("None")
                Text(verbatim: "1Password").tag(OnePasswordReference.providerName)
                if !known.contains(shown) { Text(shown).tag(shown) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(node.attributes[slot.inherit(slot.provider)] == "true")
            inheritToggle(node, slot.provider, slot.inherit(slot.provider))
            Spacer()
        }
    }

    @ViewBuilder private func connectionSourceRow(_ node: MRNGNode) -> some View {
        sourceRow(node, .connection, current: node.credentialProvider) { picked in
            node.attributes["ExternalCredentialProvider"] = picked
            node.attributes["InheritExternalCredentialProvider"] = "false"
            model.markDirty()
        }
    }

    /// For the gateway, mRemoteNG splits it in two: the mode says that a provider is used and
    /// the provider says which. One source here, so both are set together.
    @ViewBuilder private func gatewaySourceRow(_ node: MRNGNode) -> some View {
        let viaProvider = node.gatewayUseConnectionCredentials == MRNGNode.gatewayProviderMode
        sourceRow(node, .gateway, current: viaProvider ? node.gatewayCredentialProvider : "None") { picked in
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

    @ViewBuilder private func itemRow(_ node: MRNGNode, _ slot: ItemSlot) -> some View {
        let key = slot.reference, inheritKey = slot.inherit(slot.reference)
        let inheriting = node.attributes[inheritKey] == "true"
        OnePasswordItemRow(
            reference: Binding(
                get: { inheriting ? (node.resolved(key, inheritKey: inheritKey) ?? "") : (node.attributes[key] ?? "") },
                set: { typed in
                    node.attributes[key] = Self.reference(from: typed, replacing: node.attributes[key] ?? "")
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                }),
            inheriting: inheriting, labelWidth: 90) {
                inheritToggle(node, key, inheritKey)
            }
    }

    /// What is typed stays as typed. What is pasted may be 1Password's Copy Secret Reference,
    /// which goes one step too far and names a field: that step comes off.
    private static func reference(from typed: String, replacing old: String) -> String {
        let line = typed.components(separatedBy: .newlines).joined()
        guard line.count > old.count + 5, let pasted = OnePasswordReference(pasted: line) else { return line }
        return pasted.text
    }

    /// Under the rows of a 1Password source: what the other fields are for, and the password
    /// that stayed behind in the file.
    @ViewBuilder private func onePasswordNotes(_ node: MRNGNode, _ slot: ItemSlot) -> some View {
        Text(t("Editor.OnePasswordHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if !(node.attributes[slot.storedPassword] ?? "").isEmpty {
            HStack(spacing: 8) {
                Text(t("Editor.StoredPassword")).font(.caption).foregroundStyle(.secondary)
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

    struct PickerOption: Hashable {
        let value: String
        let label: String
        init(_ value: String, _ label: String) { self.value = value; self.label = label }
    }

    /// A picker over an inheritable attribute: shows the inherited value, read-only, while
    /// inheriting. A value it has no label for — written by a newer mRemoteNG — is listed as
    /// it is rather than shown as nothing.
    @ViewBuilder private func inheritablePicker(_ lbl: String, _ node: MRNGNode, _ key: String,
                                                _ inheritKey: String, fallback: String,
                                                options: [PickerOption]) -> some View {
        let inheriting = node.attributes[inheritKey] == "true"
        let raw = (inheriting ? node.resolved(key, inheritKey: inheritKey) : node.attributes[key]) ?? ""
        let value = raw.isEmpty ? fallback : raw
        let all = options.contains { $0.value == value } ? options : options + [PickerOption(value, value)]
        HStack(spacing: 8) {
            label(lbl)
            Picker("", selection: Binding(
                get: { value },
                set: { v in
                    node.attributes[key] = v
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                })) {
                ForEach(all, id: \.self) { Text($0.label).tag($0.value) }
            }
            .labelsHidden()
            .frame(maxWidth: 260)
            .disabled(inheriting)
            inheritToggle(node, key, inheritKey)
            Spacer()
        }
    }

    private func isSSH(_ node: MRNGNode) -> Bool {
        node.protocolType == "SSH1" || node.protocolType == "SSH2"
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

    /// The folder actually in effect for this node: its own (or inherited) value first,
    /// otherwise the app-wide fallback from Settings.
    private func sharedFolderLabel(_ node: MRNGNode) -> String {
        let own = node.redirectDiskDrivesCustom
        if !own.isEmpty { return (own as NSString).abbreviatingWithTildeInPath }
        return t("Settings.SharedFolderNone")
    }

    /// Caption under the toggle: name the folder that would really be shared, so enabling
    /// this never looks like it exposes the whole Mac.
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

    @ViewBuilder private func credentialsSection(_ node: MRNGNode) -> some View {
        sectionTitle(t("Editor.Category.Credentials"))
        connectionSourceRow(node)
        if node.usesOnePassword { itemRow(node, .connection) }
        inheritableField(t("Editor.Field.Username"), node, "Username", "InheritUsername")
        inheritableField(t("Editor.Field.Domain"), node, "Domain", "InheritDomain")
        if node.usesOnePassword {
            onePasswordNotes(node, .connection)
        } else {
            passwordRow(node)
        }
    }

    @ViewBuilder private func passwordRow(_ node: MRNGNode) -> some View {
        let passwordInherited = node.attributes["InheritPassword"] == "true"
        HStack {
            label(t("Editor.Field.Password"))
            Group {
                if passwordRevealed {
                    TextField("", text: $passwordPlain)
                } else {
                    SecureField("", text: $passwordPlain)
                }
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 320)
            .disabled(passwordInherited)
            .foregroundStyle(passwordInherited ? .secondary : .primary)
            .onChange(of: passwordPlain) { _, newValue in
                // While inherited, this fires only from the programmatic refresh below —
                // writing here would immediately clear the inherit flag again.
                guard node.attributes["InheritPassword"] != "true" else { return }
                // Encryption failing would leave `sealed` nil; keep whatever is stored
                // rather than replacing a good password with an empty attribute.
                guard let sealed = newValue.isEmpty ? "" : model.encrypt(newValue) else { return }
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
                // Strip trailing/leading newlines — password managers often copy with a
                // trailing \n, which silently makes the password wrong (STATUS_LOGON_FAILURE).
                if let s = NSPasteboard.general.string(forType: .string) {
                    passwordPlain = s.trimmingCharacters(in: .newlines)
                }
            } label: { Image(systemName: "doc.on.clipboard") }
            .buttonStyle(.borderless)
            .help(t("Editor.PastePassword"))
            .disabled(passwordInherited)
            inheritToggle(node, "Password", "InheritPassword") {
                // Re-read through the inheritance chain so the field shows what will
                // actually be sent (the folder's password when inheriting).
                passwordPlain = model.decryptedPassword(for: node)
            }
            Spacer()
        }
    }

    @ViewBuilder private func appearanceSection(_ node: MRNGNode) -> some View {
        sectionTitle(t("Editor.Category.Appearance"))
        HStack {
            label(t("Editor.Field.Icon"))
            Picker("", selection: attr(node, "Icon", inherit: "InheritIcon")) {
                ForEach(IconLibrary.names, id: \.self) { n in
                    HStack {
                        if let img = IconLibrary.image(n) {
                            Image(nsImage: img).resizable().frame(width: 14, height: 14)
                        }
                        Text(n)
                    }.tag(n)
                }
            }.labelsHidden().frame(maxWidth: 280)
            Spacer()
        }
    }

    @ViewBuilder private func advancedSection(_ node: MRNGNode) -> some View {
        sectionTitle(t("Editor.Category.Advanced"))
        Text(t("Editor.AdvancedNote"))
            .foregroundStyle(.secondary).font(.callout)
        let keys = node.attributes.keys.sorted()
        VStack(alignment: .leading, spacing: 4) {
            ForEach(keys, id: \.self) { k in
                HStack(alignment: .top, spacing: 8) {
                    Text(k).font(.system(.callout, design: .monospaced))
                        .frame(width: 200, alignment: .leading).foregroundStyle(.secondary)
                    Text(node.attributes[k] ?? "")
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            Button(t("Editor.Discard")) { discard() }
                .keyboardShortcut(.cancelAction)
            Button(t("Editor.ApplyClose")) { apply() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .padding(12)
    }

    // MARK: - Lifecycle

    private func load() {
        guard let node else { return }
        snapshot = node.attributes
        loadPasswords(node)
        originalPasswordPlain = passwordPlain
        dirtyAtOpen = model.dirty
    }

    /// The password fields, as the file has them now.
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
            // Don't forcibly clear dirty if the doc was already dirty before we opened.
            if !dirtyAtOpen {
                // If we entered clean, restoring also restores the clean flag.
                model.dirty = false
            } else {
                model.dirty = true
            }
            model.treeVersion &+= 1
        }
        model.editorVisible = false
    }

    private func apply() {
        // Changes are already in node.attributes (live binding); we just close.
        model.editorVisible = false
    }

    // MARK: - Helpers

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(.subheadline).bold().foregroundStyle(.secondary)
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.callout).frame(width: 90, alignment: .trailing).foregroundStyle(.secondary)
    }

    private func field(_ lbl: String, _ binding: Binding<String>) -> some View {
        HStack(spacing: 8) {
            label(lbl)
            TextField("", text: binding).textFieldStyle(.roundedBorder).frame(maxWidth: 420)
            Spacer()
        }
    }

    /// Text field paired with an "inherit from the parent folder" checkbox. While
    /// inheriting, the field shows the folder's value and is read-only — that is how one
    /// credential set gets reused by every connection under a folder: set it once on the
    /// folder, leave the children inheriting.
    @ViewBuilder private func inheritableField(_ lbl: String, _ node: MRNGNode,
                                               _ key: String, _ inheritKey: String) -> some View {
        let inheriting = node.attributes[inheritKey] == "true"
        HStack(spacing: 8) {
            label(lbl)
            TextField("", text: Binding(
                get: {
                    inheriting ? (node.resolved(key, inheritKey: inheritKey) ?? "")
                               : (node.attributes[key] ?? "")
                },
                set: { v in
                    node.attributes[key] = v
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                }))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .disabled(inheriting)
                .foregroundStyle(inheriting ? .secondary : .primary)
            inheritToggle(node, key, inheritKey)
            Spacer()
        }
    }

    /// Checkbox driving `Inherit<X>`. It only flips the flag — the node's own value is
    /// never touched, so checking the box *ignores* the per-connection credential and
    /// unchecking it brings that same value back untouched.
    @ViewBuilder private func inheritToggle(_ node: MRNGNode, _ key: String, _ inheritKey: String,
                                            onToggle: @escaping () -> Void = {}) -> some View {
        Toggle(t("Editor.Inherit"), isOn: Binding(
            get: { node.attributes[inheritKey] == "true" },
            set: { on in
                node.attributes[inheritKey] = on ? "true" : "false"
                model.markDirty()
                onToggle()
            }))
            .toggleStyle(.checkbox)
            .disabled(node.parent == nil)
            .help(node.parent == nil ? t("Editor.InheritNoParent") : t("Editor.InheritHelp"))
    }

    /// Boolean attribute stored as the "true"/"false" strings mRemoteNG writes. Shows the
    /// inherited value while inheriting; writing turns inheritance off, like the text fields.
    private func boolAttr(_ node: MRNGNode, _ key: String, inherit: String) -> Binding<Bool> {
        Binding(
            get: {
                if node.attributes[inherit] == "true" {
                    return (node.resolved(key, inheritKey: inherit) ?? "false") == "true"
                }
                return node.attributes[key] == "true"
            },
            set: { on in
                node.attributes[key] = on ? "true" : "false"
                node.attributes[inherit] = "false"
                model.markDirty()
            })
    }

    private func attr(_ node: MRNGNode, _ key: String, inherit: String? = nil) -> Binding<String> {
        Binding(
            get: { node.attributes[key] ?? "" },
            set: { v in
                // A single-line field, so a pasted line break has no meaning here — and for
                // the host it made a connection that silently went nowhere.
                node.attributes[key] = v.contains(where: \.isNewline)
                    ? v.components(separatedBy: .newlines).joined()
                    : v
                if let inherit { node.attributes[inherit] = "false" }
                model.markDirty()
            })
    }
}

/// The panel at the bottom of the sidebar. Shows the connection selected in the TREE and
/// lets the fields you change most be edited in place, writing as you type — the same model
/// mRemoteNG uses for its docked property grid, which is fed only from the tree selection
/// (ConnectionTree.tvConnections_AfterSelect -> ConfigForm.SelectedTreeNode).
///
/// The full editor sheet stays for everything else. Two surfaces onto the same MRNGNode is
/// fine because it is a class — but both must call markDirty(), or the sidebar row keeps
/// showing the old name and the change looks lost.
struct ConnectionStatusBar: View {
    @EnvironmentObject var model: AppModel
    @State private var flash: String?
    @State private var passwordPlain = ""
    @State private var passwordRevealed = false
    /// Set while the password field is being filled from the selected node, so the onChange
    /// that writes back doesn't fire for our own load and clear the inherit flag.
    @State private var loadingPassword = false
    /// While 1Password is asked for a password to copy, so a second click does not ask again.
    @State private var copyingFromOnePassword = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            content
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Where the title row used to show it, at the panel's top right.
                .overlay(alignment: .topTrailing) {
                    if let f = flash {
                        Text(f).font(.caption2).foregroundStyle(.green)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.bar, in: Capsule())
                            .padding(.top, 4).padding(.trailing, 8)
                    }
                }
                .background(.bar)
        }
        .onChange(of: model.selectedNodeID) { _, _ in loadPassword() }
        .onAppear { loadPassword() }
    }

    private func loadPassword() {
        loadingPassword = true
        // The setting decides how the field STARTS; the eye decides from then on. Or-ing
        // the two, as this first did, left the eye unable to hide anything while the
        // setting was on — it could reveal and never put it back.
        passwordRevealed = model.showPasswordPlain
        passwordPlain = model.node(byID: model.selectedNodeID).map { model.decryptedPassword(for: $0) } ?? ""
        DispatchQueue.main.async { loadingPassword = false }
    }

    @ViewBuilder private var content: some View {
        if let node = model.node(byID: model.selectedNodeID), !node.isContainer {
            VStack(alignment: .leading, spacing: 4) {
                nameRow(node)
                hostRow(node)
                editRow("person", t("StatusBar.User"), node,
                        key: "Username", inheritKey: "InheritUsername")
                // Only when it carries something. The usual way to name an account is
                // DOMAIN\\user in the username field, which leaves this empty on nearly
                // every connection — an always-blank row in a panel this small is a waste.
                // It is still there in the editor sheet for the connections that need it.
                if !domainValue(node).isEmpty {
                    editRow("building.2", t("StatusBar.Domain"), node,
                            key: "Domain", inheritKey: "InheritDomain")
                }
                passwordRow(node)
            }
        } else if let node = model.node(byID: model.selectedNodeID), node.isContainer {
            nameRow(node, trailing: String(format: t("StatusBar.Elements"), node.children.count))
        } else {
            HStack {
                Image(systemName: "rectangle.dashed").foregroundStyle(.secondary)
                Text(t("StatusBar.NoSelection")).foregroundStyle(.secondary).font(.callout)
                Spacer()
            }
        }
    }

    /// The name, editable like the rows under it. The node's own icon stands in for the row
    /// symbol, so the panel still shows what kind of connection it is now that the title is gone.
    @ViewBuilder private func nameRow(_ node: MRNGNode, trailing: String? = nil) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                NodeIconView(node: node).frame(width: 13, height: 13)
                Text(t("Editor.Field.Name")).font(.caption).foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .leading)
            }
            TextField("", text: Binding(
                get: { node.attributes["Name"] ?? "" },
                set: { v in
                    // A single line, as in the editor sheet: a pasted line break means nothing here.
                    node.attributes["Name"] = v.contains(where: \.isNewline)
                        ? v.components(separatedBy: .newlines).joined()
                        : v
                    model.markDirty()
                }))
                .textFieldStyle(.roundedBorder)
                .font(.callout)
            if let trailing {
                Text(trailing).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            copyButton(t("Editor.Field.Name"), node.attributes["Name"] ?? "")
        }
    }

    /// Host and port share a line: the port is narrow and the two are read together.
    @ViewBuilder private func hostRow(_ node: MRNGNode) -> some View {
        let portInherited = node.attributes["InheritPort"] == "true"
        HStack(spacing: 6) {
            rowLabel("network", t("StatusBar.Host"))
            TextField("", text: Binding(
                get: { node.attributes["Hostname"] ?? "" },
                set: { node.attributes["Hostname"] = $0; model.markDirty() }))
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
            Text(":").foregroundStyle(.secondary)
            TextField("", text: Binding(
                get: {
                    portInherited ? (node.resolved("Port", inheritKey: "InheritPort") ?? "")
                                  : (node.attributes["Port"] ?? "")
                },
                set: { v in
                    node.attributes["Port"] = v
                    node.attributes["InheritPort"] = "false"
                    model.markDirty()
                }))
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .frame(width: 52)
                .disabled(portInherited)
                .foregroundStyle(portInherited ? .secondary : .primary)
            copyButton(t("StatusBar.Host"), hostString(node))
        }
    }

    @ViewBuilder private func editRow(_ icon: String, _ label: String, _ node: MRNGNode,
                                      key: String, inheritKey: String) -> some View {
        let inheriting = node.attributes[inheritKey] == "true"
        let shown = inheriting ? (node.resolved(key, inheritKey: inheritKey) ?? "")
                               : (node.attributes[key] ?? "")
        HStack(spacing: 6) {
            rowLabel(icon, label)
            TextField("", text: Binding(
                get: { shown },
                set: { v in
                    node.attributes[key] = v
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                }))
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .disabled(inheriting)
                .foregroundStyle(inheriting ? .secondary : .primary)
                .help(inheriting ? t("StatusBar.InheritedHint") : "")
            copyButton(label, shown)
        }
    }

    @ViewBuilder private func passwordRow(_ node: MRNGNode) -> some View {
        if node.usesOnePassword {
            onePasswordRow(node)
        } else {
            filePasswordRow(node)
        }
    }

    /// A connection that logs on with 1Password: the item it reads, not edited here, and a
    /// copy button that asks 1Password for the password, as the tab's does. A password the
    /// file may still hold is left out: connecting does not use it.
    @ViewBuilder private func onePasswordRow(_ node: MRNGNode) -> some View {
        let reference = node.credentialReference.trimmingCharacters(in: .whitespaces)
        HStack(spacing: 6) {
            rowLabel("key", t("StatusBar.Pass"))
            TextField("", text: .constant(itemText(reference)))
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .disabled(true)
                .help(t("StatusBar.OnePasswordHint"))
            if !reference.isEmpty {
                Button { copyFromOnePassword(node) } label: {
                    if copyingFromOnePassword {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "doc.on.doc").font(.caption)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(copyingFromOnePassword)
                .help(t("StatusBar.CopyFromOnePassword"))
            }
        }
    }

    /// The item as the editor names it: title and vault once 1Password has told them,
    /// otherwise the reference as the file has it.
    private func itemText(_ reference: String) -> String {
        guard !reference.isEmpty else { return t("StatusBar.NoOnePasswordItem") }
        let name = OnePasswordNames.shared.name(of: reference)
            .map { $0.vault.isEmpty ? $0.title : "\($0.title) — \($0.vault)" }
        return String(format: t("StatusBar.OnePasswordItem"), name ?? reference)
    }

    private func copyFromOnePassword(_ node: MRNGNode) {
        copyingFromOnePassword = true
        Task {
            let copied = await model.copyOnePasswordPassword(of: node)
            copyingFromOnePassword = false
            if copied { showCopied(t("StatusBar.Pass")) }
        }
    }

    @ViewBuilder private func filePasswordRow(_ node: MRNGNode) -> some View {
        let inheriting = node.attributes["InheritPassword"] == "true"
        HStack(spacing: 6) {
            rowLabel("key", t("StatusBar.Pass"))
            Group {
                if passwordRevealed {
                    TextField("", text: $passwordPlain)
                } else {
                    SecureField("", text: $passwordPlain)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(.callout, design: .monospaced))
            .disabled(inheriting)
            .foregroundStyle(inheriting ? .secondary : .primary)
            .onChange(of: passwordPlain) { _, newValue in
                guard !loadingPassword, !inheriting else { return }
                // Encryption failing would leave `sealed` nil; keep whatever is stored
                // rather than replacing a good password with an empty attribute.
                guard let sealed = newValue.isEmpty ? "" : model.encrypt(newValue) else { return }
                node.attributes["Password"] = sealed
                node.attributes["InheritPassword"] = "false"
                model.markDirty()
            }
            Button { passwordRevealed.toggle() } label: {
                Image(systemName: passwordRevealed ? "eye.slash" : "eye").font(.caption)
            }
            .buttonStyle(.borderless)
            .help(t(passwordRevealed ? "Editor.HidePassword" : "Editor.ShowPassword"))
            copyButton(t("StatusBar.Pass"), passwordPlain)
        }
    }

    private func domainValue(_ node: MRNGNode) -> String {
        node.attributes["InheritDomain"] == "true"
            ? (node.resolved("Domain", inheritKey: "InheritDomain") ?? "")
            : (node.attributes["Domain"] ?? "")
    }

    private func rowLabel(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).frame(width: 13).foregroundStyle(.secondary).font(.caption)
            Text(text).font(.caption).foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
        }
    }

    @ViewBuilder private func copyButton(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                showCopied(label)
            } label: {
                Image(systemName: "doc.on.doc").font(.caption)
            }
            .buttonStyle(.borderless)
            .help(String(format: t("StatusBar.CopyHint"), label.lowercased()))
        }
    }

    private func showCopied(_ label: String) {
        let msg = String(format: t("StatusBar.Copied"), label)
        flash = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if flash == msg { flash = nil }
        }
    }

    private func hostString(_ node: MRNGNode) -> String {
        let h = node.hostname
        return h.isEmpty ? "" : "\(h):\(node.port)"
    }
}
