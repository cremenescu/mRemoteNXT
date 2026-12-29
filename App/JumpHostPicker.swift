// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRNGCore

/// The editor's Jump host: a pop-up with the chosen connection on it, that opens a list with a
/// field to search in. The menu it had listed every SSH connection of the file, so with a few
/// hundred of them it was taller than the screen.
struct JumpHostPicker: View {
    @EnvironmentObject private var model: AppModel
    let node: MRNGNode

    /// The list while it is open.
    @State private var list: JumpHostList?

    var body: some View {
        PopUpTitle(title: title, label: t("Editor.Field.JumpHost"), press: open)
            .popover(item: $list, arrowEdge: .bottom) { opened in
                JumpHostListView(list: opened, choose: choose) { list = nil }
            }
    }

    /// Name plus address: two bastions are often named alike, and the address is what tells
    /// them apart.
    private var title: String {
        guard let host = model.node(byID: node.jumpConnectionID), !host.isContainer
        else { return t("Editor.JumpHost.Direct") }
        return host.hostname.isEmpty ? host.name : "\(host.name) — \(host.hostname)"
    }

    private func open() {
        guard let document = model.doc else { return }
        list = JumpHostList(for: node, in: document, direct: t("Editor.JumpHost.Direct"))
    }

    private func choose(_ host: MRNGNode?) {
        list = nil
        guard host?.id ?? "" != node.jumpConnectionID else { return }
        // For a direct connection the attribute goes away rather than being written empty, so
        // a file that never used a jump host still saves exactly as it loaded.
        node.attributes[MRNGNode.jumpConnectionAttribute] = host?.id
        model.markDirty()
    }
}

/// A pop-up with one title on it. What a click opens is its owner's to show.
private struct PopUpTitle: NSViewRepresentable {
    /// Room for the row's label beside it in the smallest window the editor has.
    private static let widest: CGFloat = 320

    let title: String
    let label: String
    let press: () -> Void

    func makeNSView(context: Context) -> OwnMenuButton {
        let button = OwnMenuButton(frame: .zero, pullsDown: false)
        button.cell?.lineBreakMode = .byTruncatingMiddle
        return button
    }

    func updateNSView(_ button: OwnMenuButton, context: Context) {
        if button.titleOfSelectedItem != title {
            button.removeAllItems()
            button.addItem(withTitle: title)
        }
        button.setAccessibilityLabel(label)
        button.onPress = { [weak button] in
            // A list that closes hands the keyboard back to whatever had it. With nothing there
            // AppKit would pick the first text field of the page, which is the address: Return
            // would no longer close the editor and the next letter would be written over it.
            if let button, let window = button.window, window.firstResponder === window {
                // Its ring is for somebody who goes through the controls with Tab.
                button.focusRingType = NSApp.isFullKeyboardAccessEnabled ? .default : .none
                window.makeFirstResponder(button)
            }
            press()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: OwnMenuButton, context: Context) -> CGSize? {
        let whole = button.intrinsicContentSize
        return CGSize(width: min(whole.width, proposal.width ?? whole.width, Self.widest), height: whole.height)
    }
}

/// The list and the field over it, which has the keyboard: the arrows move the mark, Return
/// chooses the marked connection and Escape closes the list. A click chooses at once.
private struct JumpHostListView: View {
    @State private var list: JumpHostList
    let choose: (MRNGNode?) -> Void
    let close: () -> Void
    /// As high as all the rows, up to a dozen of them; a search does not change it.
    private let height: CGFloat

    init(list: JumpHostList, choose: @escaping (MRNGNode?) -> Void, close: @escaping () -> Void) {
        _list = State(initialValue: list)
        self.choose = choose
        self.close = close
        height = min(max(list.rows.reduce(10) { $0 + JumpHostRow.height(of: $1) }, 88), 327)
    }

    var body: some View {
        VStack(spacing: 0) {
            ListSearchField(prompt: t("Editor.JumpHost.Search"), typed: { list.type($0) }, press: press)
                .padding(10)
            Divider()
            Group {
                if list.rows.isEmpty {
                    Text(String(format: t("Editor.JumpHost.NotFound"), list.typed.trimmingCharacters(in: .whitespaces)))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    rows
                }
            }
            .frame(height: height)
        }
        .frame(width: 500)
    }

    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(list.rows.enumerated()), id: \.offset) { index, row in
                        JumpHostRow(row: row, chosen: list.isChosen(row), marked: index == list.marked) { pick(row) }
                    }
                }
                .padding(5)
            }
            .onAppear { proxy.scrollTo(list.marked ?? 0, anchor: .center) }
            .onChange(of: list.typed) { _, typed in
                proxy.scrollTo(list.marked ?? 0, anchor: typed.isEmpty ? .center : .top)
            }
            .onChange(of: list.marked) { _, marked in proxy.scrollTo(marked ?? 0) }
        }
    }

    private func press(_ key: ListSearchField.Key) {
        switch key {
        case .up, .down:
            list.move(key == .up ? -1 : 1)
            // The keyboard stays in the field, so VoiceOver has to be told what is marked.
            if let marked = list.marked {
                AccessibilityNotification.Announcement(JumpHostRow.spoken(list.rows[marked])).post()
            }
        case .choose:
            if let marked = list.marked { pick(list.rows[marked]) }
        case .close:
            close()
        }
    }

    private func pick(_ row: JumpHostList.Row) {
        switch row {
        case .direct: choose(nil)
        case .host(let host, _): choose(host)
        case .used, .all, .folder: break
        }
    }
}

private struct JumpHostRow: View {
    let row: JumpHostList.Row
    let chosen: Bool
    let marked: Bool
    let pick: () -> Void

    @State private var hovering = false

    static func height(of row: JumpHostList.Row) -> CGFloat {
        row == .used || row == .all ? 24 : 26
    }

    /// What a screen reader says for it.
    static func spoken(_ row: JumpHostList.Row) -> String {
        switch row {
        case .direct: return t("Editor.JumpHost.Direct")
        case .used: return t("Editor.JumpHost.Used")
        case .all: return t("Editor.JumpHost.All")
        case .folder(let folder, _): return folder.name
        case .host(let host, _):
            return [host.name, host.hostname, JumpHostList.folders(of: host)].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    var body: some View {
        Group {
            switch row {
            case .used, .all:
                Text(Self.spoken(row))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            case .folder(let folder, let depth):
                line {
                    NodeIconView(node: folder)
                        .frame(width: 16, height: 16)
                        .padding(.leading, Self.indent(depth))
                        .accessibilityHidden(true)
                    Text(folder.name).foregroundStyle(.secondary)
                }
            case .direct:
                button { Text(t("Editor.JumpHost.Direct")) }
            case .host(let host, let depth):
                button {
                    NodeIconView(node: host)
                        .frame(width: 16, height: 16)
                        .padding(.leading, Self.indent(depth ?? 0))
                    Text(host.name).frame(maxWidth: .infinity, alignment: .leading)
                    Text(host.hostname)
                        .monospacedDigit()
                        .foregroundStyle(faint)
                        .truncationMode(.middle)
                        .frame(width: depth == nil ? 102 : 150, alignment: .leading)
                    if depth == nil {
                        Text(host.parent?.name ?? "")
                            .foregroundStyle(faint)
                            .frame(width: 108, alignment: .leading)
                    }
                }
                .help([host.name, host.hostname, JumpHostList.folders(of: host)].filter { !$0.isEmpty }.joined(separator: "\n"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height(of: row))
        .foregroundStyle(marked ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(marked ? Color(nsColor: .selectedContentBackgroundColor)
                             : (hovering ? Color.primary.opacity(0.05) : Color.clear)))
    }

    private var faint: Color {
        marked ? Color(nsColor: .alternateSelectedControlTextColor).opacity(0.92) : .secondary
    }

    /// Folders deeper than a file has in practice leave the names their room.
    private static func indent(_ depth: Int) -> CGFloat { CGFloat(min(depth, 10)) * 15 }

    private func button<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Button(action: pick) { line(content) }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel(Self.spoken(row))
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// Room for the tick, then the row's own.
    private func line<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .opacity(chosen ? 1 : 0)
                .frame(width: 12)
                .accessibilityHidden(true)
            content()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A search field that has the keyboard as soon as it is there, and leaves the keys that work
/// the list under it to that list.
private struct ListSearchField: NSViewRepresentable {
    enum Key { case up, down, choose, close }

    let prompt: String
    let typed: (String) -> Void
    let press: (Key) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.delegate = context.coordinator
        // The cross that empties it only sends the action.
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.owner = self
    }

    private final class Field: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Its window is still being put on the screen.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeKey()
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: ListSearchField
        private var text = ""

        init(_ owner: ListSearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { changed(field) }
        }

        @objc func changed(_ field: NSSearchField) {
            guard field.stringValue != text else { return }
            text = field.stringValue
            owner.typed(text)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): owner.press(.up)
            case #selector(NSResponder.moveDown(_:)): owner.press(.down)
            case #selector(NSResponder.insertNewline(_:)): owner.press(.choose)
            case #selector(NSResponder.cancelOperation(_:)): owner.press(.close)
            default: return false
            }
            return true
        }
    }
}
