// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRNGCore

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
    /// The field that has the keyboard, by the attribute it edits.
    @FocusState private var focusedField: String?
    @StateObject private var editEnder = PanelEditEnder()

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
        .onChange(of: model.selectedNodeID) { _, _ in
            // The panel shows another connection now, and a field still being edited would
            // take the typing for it. Ended a turn later, once the field shows that
            // connection, so what the edit hands back as it ends is its own value.
            if focusedField != nil {
                let ender = editEnder
                DispatchQueue.main.async { ender.endEditing() }
            }
            loadPassword()
        }
        .onChange(of: focusedField) { _, field in
            if field == nil { editEnder.stop() } else { editEnder.start() }
        }
        .onAppear { loadPassword() }
        .onDisappear { editEnder.stop() }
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
                .focused($focusedField, equals: "Name")
            if let trailing {
                Text(trailing).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            copyButton(t("Editor.Field.Name"), node.attributes["Name"] ?? "")
            // The name is always the node's own; the room keeps the column of chains below.
            chainSlot(node, nil)
        }
    }

    /// Host and port share a line: the port is narrow and the two are read together. The
    /// host is always the connection's own; the port can come from a folder.
    @ViewBuilder private func hostRow(_ node: MRNGNode) -> some View {
        let portInherited = node.inherits("InheritPort")
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                rowLabel("network", t("StatusBar.Host"))
                TextField("", text: Binding(
                    get: { node.attributes["Hostname"] ?? "" },
                    set: { node.attributes["Hostname"] = $0; model.markDirty() }))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .focused($focusedField, equals: "Hostname")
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
                    .focused($focusedField, equals: "Port")
                copyButton(t("StatusBar.Host"), hostString(node))
                chainSlot(node, "InheritPort")
            }
            inheritedCaption(node, "InheritPort", format: "StatusBar.PortInheritedFrom")
        }
    }

    @ViewBuilder private func editRow(_ icon: String, _ label: String, _ node: MRNGNode,
                                      key: String, inheritKey: String) -> some View {
        let inheriting = node.inherits(inheritKey)
        let shown = inheriting ? (node.resolved(key, inheritKey: inheritKey) ?? "")
                               : (node.attributes[key] ?? "")
        VStack(alignment: .leading, spacing: 1) {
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
                    .focused($focusedField, equals: key)
                copyButton(label, shown)
                chainSlot(node, inheritKey)
            }
            inheritedCaption(node, inheritKey)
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
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                rowLabel("key", t("StatusBar.Pass"))
                TextField("", text: .constant(itemText(reference)))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .disabled(true)
                    .help(t("StatusBar.OnePasswordHint"))
                Button { copyFromOnePassword(node) } label: {
                    if copyingFromOnePassword {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "doc.on.doc").font(.caption)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(copyingFromOnePassword || reference.isEmpty)
                // Kept in its place without an item, like the other rows' copy buttons.
                .opacity(reference.isEmpty ? 0 : 1)
                .help(reference.isEmpty ? "" : t("StatusBar.CopyFromOnePassword"))
                chainSlot(node, "InheritUserViaAPI")
            }
            inheritedCaption(node, "InheritUserViaAPI")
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
        let inheriting = node.inherits("InheritPassword")
        VStack(alignment: .leading, spacing: 1) {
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
                .focused($focusedField, equals: "Password")
                .onChange(of: passwordPlain) { _, newValue in
                    // Only what was typed. Filling the field from the node, after a selection
                    // or a click on the chain, leaves the stored password as it is: one that
                    // does not decrypt would otherwise be written back empty.
                    guard !loadingPassword, !node.inherits("InheritPassword"),
                          newValue != model.decryptedPassword(for: node) else { return }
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
                chainSlot(node, "InheritPassword", then: reloadPasswordText)
            }
            inheritedCaption(node, "InheritPassword")
        }
    }

    private func domainValue(_ node: MRNGNode) -> String {
        node.inherits("InheritDomain")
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

    /// The chain of a row, as in the editor sheet, or nil at the top of the tree, where there
    /// is no folder to inherit from.
    private func chain(_ node: MRNGNode, _ inheritKey: String, then: (() -> Void)? = nil) -> InheritChain? {
        guard let parent = node.parent else { return nil }
        let inheriting = node.inherits(inheritKey)
        return InheritChain(inheriting: inheriting,
                            folder: node.inheritSource(inheritKey)?.name ?? parent.name,
                            compact: true) {
            node.attributes[inheritKey] = inheriting ? "false" : "true"
            model.markDirty()
            then?()
        }
    }

    /// A row's chain, or the room one takes, so the chains of the panel stay in one column.
    /// Nothing at the top of the tree, where no row has one.
    @ViewBuilder private func chainSlot(_ node: MRNGNode, _ inheritKey: String?,
                                        then: (() -> Void)? = nil) -> some View {
        if let inheritKey, let chain = chain(node, inheritKey, then: then) {
            chain
        } else if node.parent != nil {
            Color.clear.frame(width: 20, height: 1)
        }
    }

    /// Under a row whose value comes from a folder: which folder, as in the editor sheet.
    @ViewBuilder private func inheritedCaption(_ node: MRNGNode, _ inheritKey: String,
                                               format: String = "Editor.InheritedFrom") -> some View {
        if let source = node.inheritSource(inheritKey) {
            Text(String(format: t(format), source.name))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                // Under the field, past the row's symbol and label.
                .padding(.leading, 69)
        }
    }

    /// After a click on the password's chain: the field shows the password the node now
    /// resolves to, without the write-back typing does and without touching the eye.
    private func reloadPasswordText() {
        loadingPassword = true
        passwordPlain = model.node(byID: model.selectedNodeID).map { model.decryptedPassword(for: $0) } ?? ""
        DispatchQueue.main.async { loadingPassword = false }
    }

    /// Kept in its place when there is nothing to copy, so the buttons and the chains of the
    /// rows stay in one column.
    @ViewBuilder private func copyButton(_ label: String, _ value: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            showCopied(label)
        } label: {
            Image(systemName: "doc.on.doc").font(.caption)
        }
        .buttonStyle(.borderless)
        .help(value.isEmpty ? "" : String(format: t("StatusBar.CopyHint"), label.lowercased()))
        .disabled(value.isEmpty)
        .opacity(value.isEmpty ? 0 : 1)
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

/// Ends the edit in a field of the panel when the mouse goes down anywhere else in its
/// window. The tree above is a List whose rows take their clicks with a tap gesture and
/// never become first responder, so a click on another connection left the caret in the
/// field, which by then showed that connection and would have taken the typing for it.
private final class PanelEditEnder: ObservableObject {
    private var monitor: Any?
    private weak var window: NSWindow?

    /// A field of the panel has just taken the keyboard, which it only does in the window
    /// in front.
    func start() {
        guard monitor == nil, let window = NSApp.keyWindow else { return }
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            self?.mouseDown(event)
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
    }

    /// Ends the edit, if a field of the window is still being edited.
    func endEditing() {
        guard let window, editedField(in: window) != nil else { return }
        window.makeFirstResponder(nil)
    }

    /// The click goes on in every case and does what it always did, once the edit has
    /// ended. One inside the field itself is left alone: it places the caret or selects.
    private func mouseDown(_ event: NSEvent) {
        guard let window, event.window === window,
              let field = editedField(in: window),
              !field.convert(field.bounds, to: nil).contains(event.locationInWindow)
        else { return }
        window.makeFirstResponder(nil)
    }

    /// The field being edited. AppKit edits a text field through the window's field editor,
    /// which is then the first responder and has the field as its delegate.
    private func editedField(in window: NSWindow) -> NSView? {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return (editor.delegate as? NSView) ?? editor
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
