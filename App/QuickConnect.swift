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
/// Return opens a menu of the protocols, on the one the address will most likely want
/// (a `ssh://` in front, the protocol it was used with before, or the one shown beside the
/// field), so a second Return connects. ⌘Return connects at once with that protocol.
/// The field's arrow lists the Quick Connects made before.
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
    private let picker = ProtocolButton(frame: .zero, pullsDown: true)
    private var currentProtocol = QuickConnectHistory.lastProtocol
    private var history: [QuickConnectHistoryEntry] = QuickConnectHistory.entries
    private var keyMonitor: Any?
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
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let historyObserver { NotificationCenter.default.removeObserver(historyObserver) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        } else if keyMonitor == nil {
            // ⌘Return is caught before it reaches the field: a text field gets no
            // insertNewline: for it, only a beep.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEditing(in: event.window), Self.isReturn(event),
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
                else { return event }
                self.connectNow()
                return nil
            }
        }
    }

    // MARK: - Protocols

    /// Shown on the button, ticked in its menu, and used by ⌘Return.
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

    /// Picking a protocol, even the one already ticked, connects when there is an address
    /// in the field; otherwise it only becomes the protocol to connect with.
    @objc private func pickerChosen(_ item: NSMenuItem) {
        guard let proto = item.representedObject as? String else { return }
        if QuickConnectAddress.parse(field.stringValue) != nil {
            connect(with: proto)
        } else {
            selectedProtocol = proto
            QuickConnectHistory.lastProtocol = proto
        }
    }

    @objc private func clearHistory() {
        QuickConnectHistory.clear()
    }

    // MARK: - Connecting

    /// The protocol the typed text most likely wants.
    private func likelyProtocol(for text: String) -> String {
        if let p = QuickConnectAddress.parse(text)?.protocolType { return p }
        let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let used = history.first(where: { $0.address.lowercased() == typed }) { return used.protocolType }
        return selectedProtocol
    }

    /// Return: the protocols, in a menu under the field.
    private func showProtocolMenu() {
        let text = field.stringValue
        guard QuickConnectAddress.parse(text) != nil else { NSSound.beep(); return }
        let likely = likelyProtocol(for: text)
        let menu = NSMenu()
        var highlighted: NSMenuItem?
        for proto in QuickConnectAddress.protocols {
            let item = protocolItem(proto, action: #selector(protocolChosen(_:)))
            if proto == likely { item.state = .on; highlighted = item }
            menu.addItem(item)
        }
        // Whole, below the field. Positioned on the likely item instead, the menu had to
        // scroll near the top of the screen to show the ones above it. The likely one is
        // highlighted by moving down to it once the menu is up, so Return takes it.
        if let highlighted, let index = menu.items.firstIndex(of: highlighted) {
            RunLoop.main.perform(inModes: [.eventTracking]) {
                for _ in 0...index { Self.postKey(NSDownArrowFunctionKey, code: 125) }
            }
        }
        let y = field.isFlipped ? field.bounds.maxY + 4 : field.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: field)
    }

    /// A key press, as the open menu would get it from the keyboard.
    private static func postKey(_ key: Int, code: UInt16) {
        let chars = String(Character(UnicodeScalar(UInt16(key))!))
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: 0, context: nil, characters: chars,
                                            charactersIgnoringModifiers: chars, isARepeat: false,
                                            keyCode: code) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    @objc private func protocolChosen(_ item: NSMenuItem) {
        guard let proto = item.representedObject as? String else { return }
        connect(with: proto)
    }

    /// ⌘Return.
    private func connectNow() {
        connect(with: likelyProtocol(for: field.stringValue))
    }

    private func connect(with proto: String) {
        guard let model else { return }
        selectedProtocol = proto
        QuickConnectHistory.lastProtocol = proto
        model.quickConnect(field.stringValue, protocolType: proto, in: window) { [weak self] connected in
            guard connected, let self else { return }
            self.field.stringValue = ""
            // The new tab takes the keyboard.
            self.window?.makeFirstResponder(nil)
        }
    }

    // MARK: - Keys

    private static func isReturn(_ event: NSEvent) -> Bool {
        event.keyCode == 36 || event.keyCode == 76 // Return, keypad Enter
    }

    private func isEditing(in window: NSWindow?) -> Bool {
        guard let window, window === self.window, let editor = field.currentEditor() else { return false }
        return window.firstResponder === editor
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                connectNow()
            } else {
                showProtocolMenu()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc: empty the field, or leave it when it is empty already.
            if field.stringValue.isEmpty { window?.makeFirstResponder(nil) } else { field.stringValue = "" }
            return true
        default:
            return false
        }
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

    /// Picking from the list shows that entry's protocol beside the field.
    func comboBoxSelectionDidChange(_ notification: Notification) {
        let i = field.indexOfSelectedItem
        guard history.indices.contains(i) else { return }
        selectedProtocol = history[i].protocolType
    }
}

/// The protocol button: drawn as a pull-down, but a click opens the menu its owner builds.
final class ProtocolButton: NSPopUpButton {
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
}
