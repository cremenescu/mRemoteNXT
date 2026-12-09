// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import MRNGCore

/// Quick Connect's logon sheet: the logon typed in, or a 1Password item whose website names
/// the host. Like RDPLaunch.askCredentials, a sheet on the window when there is one.
enum QuickConnectLogon {
    enum Answer {
        /// Typed in; the user name is already written to the node.
        case typed(password: String)
        /// The item to log on with; its secrets are read when the connection opens.
        case onePassword(OnePasswordReference)
    }

    /// `matches`: the 1Password items for the host, best first. The item used with this
    /// address before (`remembered`) is picked when it is among them, else the first one
    /// naming the same port; one naming the host with another port is listed, not picked.
    /// `completion` gets nil when cancelled.
    static func ask(for node: MRNGNode, matches found: [OnePasswordMatch.Match], remembered: String?,
                    note: String, in window: NSWindow?, completion: @escaping (Answer?) -> Void) {
        let matches = found.map(\.item)
        let alert = NSAlert()
        let port = node.port == MRNGNode.defaultPort(for: node.protocolType) ? "" : ":\(node.port)"
        alert.messageText = String(format: t("RDPOpen.Title"), node.hostname + port)
        alert.informativeText = note

        let source = NSPopUpButton(frame: .zero, pullsDown: false)
        source.addItem(withTitle: t("QuickConnect.OnePassword.Typed"))
        for item in matches {
            let detail = item.detail.isEmpty ? "" : " — " + item.detail
            source.addItem(withTitle: "\(item.title)\(detail) (\(item.vaultName))")
        }
        source.setAccessibilityLabel(t("QuickConnect.OnePassword"))
        let label = NSTextField(labelWithString: t("QuickConnect.OnePassword"))
        let sourceRow = NSStackView(views: [label, source])
        sourceRow.spacing = 8

        let user = NSTextField(string: node.domain.isEmpty ? node.username : node.domain + "\\" + node.username)
        user.placeholderString = t("Editor.Field.Username")
        let pass = NSSecureTextField(string: "")
        pass.placeholderString = t("Editor.Field.Password")

        let stack = NSStackView(views: [sourceRow, user, pass])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: 88)
        for f in [user, pass] { f.widthAnchor.constraint(equalToConstant: 300).isActive = true }
        source.widthAnchor.constraint(lessThanOrEqualToConstant: 300 - label.fittingSize.width - 8).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: t("RDPOpen.Connect"))
        alert.addButton(withTitle: t("Delete.Cancel"))

        // The item used before with this address, else the best match.
        let references = matches.map { OnePasswordReference(vault: $0.vaultID, item: $0.id) }
        let before = remembered.flatMap { OnePasswordReference($0) }.flatMap { r in
            references.firstIndex { $0.vault == r.vault && $0.item == r.item }
        }
        let pick = before ?? (found.first?.samePort == true ? 0 : nil)
        source.selectItem(at: pick.map { $0 + 1 } ?? 0)
        let fieldsShown = Toggle { usesItem in
            user.isEnabled = !usesItem
            pass.isEnabled = !usesItem
        }
        source.target = fieldsShown
        source.action = #selector(Toggle.changed(_:))
        fieldsShown.changed(source)
        alert.window.initialFirstResponder = source.indexOfSelectedItem > 0 ? source
            : (user.stringValue.isEmpty ? user : pass)

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            withExtendedLifetime(fieldsShown) {}
            guard response == .alertFirstButtonReturn else { completion(nil); return }
            let index = source.indexOfSelectedItem
            if index > 0, references.indices.contains(index - 1) {
                completion(.onePassword(references[index - 1]))
                return
            }
            var name = user.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            var domain = ""
            if let r = name.range(of: "\\") {
                domain = String(name[..<r.lowerBound])
                name = String(name[r.upperBound...])
            }
            node.attributes["Username"] = name
            node.attributes["Domain"] = domain
            completion(.typed(password: pass.stringValue))
        }
        guard let window else { finish(alert.runModal()); return }
        alert.beginSheetModal(for: window, completionHandler: finish)
    }

    /// Target for the pop-up: greys the typed fields out while an item is chosen.
    private final class Toggle: NSObject {
        let apply: (Bool) -> Void
        init(_ apply: @escaping (Bool) -> Void) { self.apply = apply }
        @objc func changed(_ sender: NSPopUpButton) { apply(sender.indexOfSelectedItem > 0) }
    }
}
