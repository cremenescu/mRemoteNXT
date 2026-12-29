// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRNGCore

/// The Quick Connects made, newest first, and the protocol last used. Kept in the
/// preferences, not in the connection file: they belong to this Mac, not to the file.
enum QuickConnectHistory {
    private static let historyKey = "quickConnectHistory"
    private static let protocolKey = "quickConnectProtocol"
    /// Posted when the history changes, so every window's field lists the same.
    static let didChange = Notification.Name("QuickConnectHistoryDidChange")

    static var entries: [QuickConnectHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let list = try? JSONDecoder().decode([QuickConnectHistoryEntry].self, from: data)
        else { return [] }
        return list
    }

    static func remember(_ entry: QuickConnectHistoryEntry) {
        save(QuickConnectHistoryEntry.adding(entry, to: entries))
        lastProtocol = entry.protocolType
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: historyKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The whole list at once, as an imported settings file brings it.
    static func replace(with list: [QuickConnectHistoryEntry]) {
        save(list)
    }

    private static func save(_ list: [QuickConnectHistoryEntry]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The protocol the field starts on: the one last connected with, RDP at first.
    static var lastProtocol: String {
        get {
            let p = UserDefaults.standard.string(forKey: protocolKey) ?? ""
            return QuickConnectAddress.protocols.contains(p) ? p : "RDP"
        }
        set { UserDefaults.standard.set(newValue, forKey: protocolKey) }
    }
}

/// The toolbar's Quick Connect: a field for the host and, right after it, the protocol.
///
/// Return connects at once, with the protocol QuickConnectAddress.protocolToConnect decides
/// on: a scheme in front, a standard port, the protocol the address was used with before,
/// or the one shown beside the field. Choosing a protocol beside the field, or an entry from
/// the field's list of the Quick Connects made before, connects nothing: it sets the
/// protocol and writes its standard port into the field, so the address shows where Return
/// will go.
struct QuickConnectBar: NSViewRepresentable {
    @EnvironmentObject var model: AppModel

    func makeNSView(context: Context) -> QuickConnectControl {
        let control = QuickConnectControl()
        control.model = model
        return control
    }

    func updateNSView(_ control: QuickConnectControl, context: Context) {
        control.model = model
    }
}

final class QuickConnectControl: NSStackView, NSComboBoxDataSource, NSComboBoxDelegate {
    weak var model: AppModel?

    private let field = NSComboBox()
    /// Looks like a pull-down, opens a menu of its own (showPickerMenu): a pop-up opens with
    /// the chosen item over the button, so near the top of the screen it had to be scrolled
    /// up, and a pull-down's own menu shows no pictures and connects nothing.
    private let picker = OwnMenuButton(frame: .zero, pullsDown: true)
    private var currentProtocol = QuickConnectHistory.lastProtocol
    private var history: [QuickConnectHistoryEntry] = QuickConnectHistory.entries
    /// The port the last choice of a protocol wrote into the field, while it is still there.
    /// The next choice replaces it; a port typed by hand stays.
    private var filledPort: Int?
    private var historyObserver: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        alignment = .centerY

        field.usesDataSource = true
        field.dataSource = self
        field.delegate = self
        field.completes = true
        field.numberOfVisibleItems = 12
        field.placeholderString = t("QuickConnect.Placeholder")
        field.toolTip = t("QuickConnect.Help")
        field.setAccessibilityLabel(t("QuickConnect.Title"))
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 230).isActive = true

        picker.toolTip = t("QuickConnect.Protocol")
        picker.setAccessibilityLabel(t("QuickConnect.Protocol"))
        fillPicker()

        addArrangedSubview(field)
        addArrangedSubview(picker)

        historyObserver = NotificationCenter.default.addObserver(
            forName: QuickConnectHistory.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadHistory() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let historyObserver { NotificationCenter.default.removeObserver(historyObserver) }
    }

    // MARK: - Protocols

    /// Shown on the button, ticked in its menu, and used by Return when neither the address
    /// nor the history decides.
    private var selectedProtocol: String {
        get { currentProtocol }
        set {
            currentProtocol = newValue
            guard let title = picker.menu?.items.first else { return }
            title.title = newValue
            title.image = Self.icon(newValue)
        }
    }

    /// The button's own menu holds only its title (a pull-down shows its first item); the
    /// menu that opens is built on each click, see showPickerMenu.
    private func fillPicker() {
        picker.removeAllItems()
        picker.menu?.addItem(NSMenuItem(title: currentProtocol, action: nil, keyEquivalent: ""))
        picker.onPress = { [weak self] in self?.showPickerMenu() }
        selectedProtocol = currentProtocol
    }

    private func protocolItem(_ proto: String, action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: proto, action: action, keyEquivalent: "")
        item.representedObject = proto
        item.image = Self.icon(proto)
        item.target = action == nil ? nil : self
        return item
    }

    /// The protocol's picture from mRemoteNG's icon set, the one the tab and the sidebar
    /// show, at menu size.
    private static func icon(_ proto: String) -> NSImage? {
        guard let original = IconLibrary.image(QuickConnectAddress.iconName(for: proto)),
              let image = original.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    /// The protocols, whole below the button, then Clear History.
    private func showPickerMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for proto in QuickConnectAddress.protocols {
            let item = protocolItem(proto, action: #selector(pickerChosen(_:)))
            item.state = proto == selectedProtocol ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(title: t("QuickConnect.ClearHistory"),
                               action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !history.isEmpty
        menu.addItem(clear)
        let y = picker.isFlipped ? picker.bounds.maxY + 4 : picker.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: picker)
    }

    @objc private func pickerChosen(_ item: NSMenuItem) {
        guard let proto = item.representedObject as? String else { return }
        choose(proto, text: field.stringValue)
    }

    /// A protocol chosen beside the field or from the history: it becomes the protocol to
    /// connect with, and `text` goes into the field without a scheme and with the protocol's
    /// standard port when it has no port, or only one written in by an earlier choice.
    /// Nothing connects.
    private func choose(_ proto: String, text: String) {
        selectedProtocol = proto
        QuickConnectHistory.lastProtocol = proto
        let port = QuickConnectAddress.parse(text)?.port
        guard let newText = QuickConnectAddress.text(text, choosing: proto, filledPort: filledPort) else { return }
        if port == nil || port == filledPort { filledPort = MRNGNode.defaultPort(for: proto) }
        field.stringValue = newText
    }

    @objc private func clearHistory() {
        QuickConnectHistory.clear()
    }

    // MARK: - Connecting

    /// Return: connect, with the protocol the address, the history or the button decides on.
    private func connectNow() {
        guard let proto = QuickConnectAddress.protocolToConnect(field.stringValue, history: history,
                                                                 shown: selectedProtocol)
        else { NSSound.beep(); return }
        connect(with: proto)
    }

    private func connect(with proto: String) {
        guard let model else { return }
        selectedProtocol = proto
        QuickConnectHistory.lastProtocol = proto
        model.quickConnect(field.stringValue, protocolType: proto, in: window) { [weak self] connected in
            guard connected, let self else { return }
            self.field.stringValue = ""
            self.filledPort = nil
            // The new tab takes the keyboard.
            self.window?.makeFirstResponder(nil)
        }
    }

    // MARK: - Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            connectNow()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc: empty the field, or leave it when it is empty already.
            if field.stringValue.isEmpty { window?.makeFirstResponder(nil) } else { field.stringValue = "" }
            return true
        default:
            return false
        }
    }

    /// A port changed by hand is a typed one from then on.
    func controlTextDidChange(_ notification: Notification) {
        if QuickConnectAddress.parse(field.stringValue)?.port != filledPort { filledPort = nil }
    }

    // MARK: - History (the field's own list)

    private func reloadHistory() {
        history = QuickConnectHistory.entries
        field.reloadData()
    }

    func numberOfItems(in comboBox: NSComboBox) -> Int { history.count }

    func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
        history.indices.contains(index) ? history[index].text : nil
    }

    func comboBox(_ comboBox: NSComboBox, indexOfItemWithStringValue string: String) -> Int {
        history.firstIndex { $0.text.caseInsensitiveCompare(string) == .orderedSame } ?? NSNotFound
    }

    /// Typing completes from the history, with or without the protocol in front.
    func comboBox(_ comboBox: NSComboBox, completedString string: String) -> String? {
        guard !string.isEmpty else { return nil }
        for entry in history {
            if entry.text.lowercased().hasPrefix(string.lowercased()) {
                return string + entry.text.dropFirst(string.count)
            }
            if entry.address.lowercased().hasPrefix(string.lowercased()) {
                return string + entry.address.dropFirst(string.count)
            }
        }
        return nil
    }

    /// Picking from the list chooses that entry's protocol, as the button beside the field
    /// does, and connects nothing.
    func comboBoxSelectionDidChange(_ notification: Notification) {
        let i = field.indexOfSelectedItem
        guard history.indices.contains(i) else { return }
        let entry = history[i]
        // The combo box writes the entry's own text into the field after telling us.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.filledPort = nil
            self.choose(entry.protocolType, text: entry.address)
        }
    }
}

/// Drawn as a pull-down or a pop-up, but a click opens what its owner puts under it: the menu of
/// protocols here, the list of jump hosts in the editor.
final class OwnMenuButton: NSPopUpButton {
    var onPress: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard let onPress else { return super.mouseDown(with: event) }
        highlight(true)
        onPress()
        highlight(false)
    }

    /// Space or VoiceOver press: the same menu.
    override func performClick(_ sender: Any?) {
        guard let onPress else { return super.performClick(sender) }
        onPress()
    }

    /// The arrows too: they would open the menu it has as a pop-up, with only its title in it.
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow?, .downArrow?: performClick(nil)
        default: super.keyDown(with: event)
        }
    }
}
