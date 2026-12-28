// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine

/// What can stand in the toolbar of a document window, each under the name macOS remembers it by.
enum ToolbarIcon: String, CaseIterable {
    case newConnection, save, edit, fullScreen, ctrlAltDel, settings, files, quickConnect
    case connectionInfo, newFolder, expandAll, collapseAll
    case reconnect, copyPassword

    /// What the toolbar has at first, all of it before the title of the window. In a narrow one
    /// macOS puts away what no longer fits, from the end of the bar. The icons that are not here
    /// wait in View > Customize Toolbar.
    static let atFirst: [Self] = [.newConnection, .save, .edit, .fullScreen, .ctrlAltDel, .settings, .files,
                                  .quickConnect, .connectionInfo, .newFolder, .expandAll, .collapseAll]
    /// Above the list or at the right end of the bar, these go away with the list.
    static let forList: [Self] = [.newFolder, .expandAll, .collapseAll]

    var name: String {
        switch self {
        case .newFolder: return t("Toolbar.NewFolder")
        case .expandAll: return t("Toolbar.ExpandAll")
        case .collapseAll: return t("Toolbar.CollapseAll")
        case .newConnection: return t("Toolbar.NewConnection")
        case .fullScreen: return t("Context.FullScreen")
        case .ctrlAltDel: return t("Context.SendCtrlAltDel")
        case .files: return t("Context.SFTP")
        case .quickConnect: return t("QuickConnect.Title")
        case .save: return t("Menu.Save")
        case .edit: return t("Context.EditConnection")
        case .reconnect: return t("Context.Reconnect")
        case .copyPassword: return t("Context.CopyPassword")
        case .connectionInfo: return t("Context.ConnectionInfo")
        case .settings: return t("Settings.Title")
        }
    }

    /// The field and the button of Quick Connect have hints of their own.
    var hint: String? {
        switch self {
        case .quickConnect: return nil
        case .save: return t("Toolbar.Save")
        case .edit: return t("Toolbar.EditSelected")
        default: return name
        }
    }

    var symbol: String? {
        switch self {
        case .newFolder: return "folder.badge.plus"
        case .expandAll: return "arrow.up.and.line.horizontal.and.arrow.down"
        case .collapseAll: return "arrow.down.and.line.horizontal.and.arrow.up"
        case .newConnection: return "plus.rectangle"
        case .fullScreen: return "arrow.up.left.and.arrow.down.right"
        case .ctrlAltDel: return "keyboard"
        case .files: return "arrow.left.arrow.right"
        case .quickConnect: return nil
        case .save: return "square.and.arrow.down"
        case .edit: return "slider.horizontal.3"
        case .reconnect: return "arrow.clockwise"
        case .copyPassword: return "key"
        case .connectionInfo: return "info.circle"
        case .settings: return "gearshape"
        }
    }

    /// What a click does now. nil when there is nothing to do: the icon is grey then, but keeps
    /// its place, so the bar does not move from one tab to the next.
    @MainActor func action(in model: AppModel) -> (() -> Void)? {
        let session = model.frontSession
        switch self {
        case .newFolder: return model.doc == nil ? nil : { model.addFolder() }
        case .expandAll: return model.doc == nil ? nil : { model.expandAll() }
        case .collapseAll: return model.doc == nil ? nil : { model.collapseAll() }
        case .newConnection: return model.doc == nil ? nil : { model.addConnection() }
        case .fullScreen:
            guard let session, session.showsDesktop else { return nil }
            return { model.setFullScreen(session, !model.fullScreenSessionIDs.contains(session.id)) }
        case .ctrlAltDel:
            guard let session, session.takesCtrlAltDel else { return nil }
            return { model.sendCtrlAltDel(session) }
        case .files:
            guard let session, session.kind == .ssh else { return nil }
            return { model.openSFTP(session.node) }
        case .quickConnect: return nil
        case .save: return model.dirty ? { model.save() } : nil
        case .edit: return model.selectedNodeID == nil ? nil : { model.editorVisible = true }
        case .reconnect:
            guard let session else { return nil }
            return { model.reconnect(session) }
        case .copyPassword:
            guard let session, session.copiesPassword else { return nil }
            return { model.copyPassword(session) }
        case .connectionInfo:
            guard let session, session.kind == .rdp else { return nil }
            return { ConnectionInfoWindow.show(session) }
        case .settings: return { WindowRouter.shared.openWindowAction?(id: "preferences") }
        }
    }
}

/// The toolbar of one document window.
///
/// Made with AppKit and not with SwiftUI's toolbar(id:), which does not keep what the user
/// arranged in View > Customize Toolbar: at the next start some icons came back in another place,
/// and with icons that are only in Customize Toolbar the app could stop right there.
@MainActor
final class MainToolbar: NSObject, NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation {
    private let toolbar = NSToolbar(identifier: "document")
    private weak var model: AppModel?
    private weak var window: NSWindow?
    private var watching: Set<AnyCancellable> = []
    private var isUpdateDue = false
    /// Those that have something to do now.
    private var working: Set<ToolbarIcon> = []
    private let seenAboveList = NSHashTable<NSToolbarItem>.weakObjects()

    init(_ model: AppModel) {
        self.model = model
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
    }

    func install(in window: NSWindow) {
        guard self.window !== window, let model else { return }
        self.window = window
        window.toolbar = toolbar
        update()
        // Whatever can change an icon: the model, the language, Customize Toolbar (a sheet), and
        // the list, made anew for another language.
        let center = NotificationCenter.default
        watching = []
        for news in [model.objectWillChange.eraseToAnyPublisher(),
                     LanguageManager.shared.objectWillChange.eraseToAnyPublisher(),
                     center.publisher(for: NSWindow.willBeginSheetNotification, object: window).map { _ in }.eraseToAnyPublisher(),
                     center.publisher(for: NSWindow.didEndSheetNotification, object: window).map { _ in }.eraseToAnyPublisher(),
                     center.publisher(for: NSSplitView.didResizeSubviewsNotification).map { _ in }.eraseToAnyPublisher()] {
            news.sink { [weak self] in self?.updateSoon() }.store(in: &watching)
        }
        // How an icon is drawn is told at once, before macOS begins to move them: told later, it can
        // leave one of them outside the oval it shares with its neighbours.
        let arranged = toolbar.publisher(for: \.itemIdentifiers).map { _ in }
        arranged.sink { [weak self] in
            self?.drawIcons()
            self?.updateSoon()
        }.store(in: &watching)
        // One is made anew only when macOS is done moving them, which takes it 0.6 seconds: sooner,
        // it can leave an oval at a width it was passing through.
        arranged.merge(with: center.publisher(for: NSWindow.didEndSheetNotification).map { _ in })
            .debounce(for: .seconds(0.7), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.renewMoved() }
            .store(in: &watching)
    }

    /// Once for all that changes in one go, and after it has changed.
    private func updateSoon() {
        guard !isUpdateDue else { return }
        isUpdateDue = true
        DispatchQueue.main.async { [weak self] in
            self?.isUpdateDue = false
            self?.update()
        }
    }

    private func update() {
        guard let model else { return }
        working = Set(toolbar.items.compactMap(\.icon).filter { $0.action(in: model) != nil })
        toolbar.items.forEach(name)
        toolbar.validateVisibleItems()
        followList()
    }

    private func name(_ item: NSToolbarItem) {
        guard let icon = item.icon else { return }
        if item.label != icon.name { item.label = icon.name }
        if item.paletteLabel != icon.name { item.paletteLabel = icon.name }
        if item.toolTip != icon.hint { item.toolTip = icon.hint }
        if let button = item as? NSMenuToolbarItem {
            // Told here: macOS does not ask it of an icon that has a menu.
            if button.isEnabled != working.contains(icon) { button.isEnabled.toggle() }
            button.menu.items.last?.title = ToolbarIcon.newFolder.name
        }
    }

    /// Not an NSHostingMenu: macOS copies the menu of an icon that does not fit, to show it in the
    /// » menu, and an NSHostingMenu cannot be copied, so the app would stop there.
    private func newConnectionMenu() -> NSMenu {
        let menu = NSMenu()
        for type in AppModel.newConnectionTypes {
            let item = menu.addItem(withTitle: type, action: #selector(addConnection(_:)), keyEquivalent: "")
            item.target = self
            item.image = NewConnectionTypeItems.icon(type)
        }
        menu.addItem(.separator())
        let folder = menu.addItem(withTitle: "", action: #selector(addFolder(_:)), keyEquivalent: "")
        folder.target = self
        folder.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)
        return menu
    }

    private enum Place { case aboveList, beforeTitle, atEnd }

    /// The icons in the toolbar, each with where it stands.
    private var placed: [(index: Int, item: NSToolbarItem, icon: ToolbarIcon, place: Place)] {
        var place = Place.aboveList
        return toolbar.items.enumerated().compactMap { index, item in
            if item is NSTrackingSeparatorToolbarItem {
                place = .beforeTitle
            } else if item.itemIdentifier == .flexibleSpace, place == .beforeTitle {
                place = .atEnd
            }
            return item.icon.map { (index, item, $0, place) }
        }
    }

    /// An icon is drawn by where it stands. Before the title it shares an oval with its neighbours;
    /// past a flexible space, once the user has put one there, it is at the right end of the bar,
    /// with no oval; above the list macOS draws none.
    private func drawIcons() {
        for (_, item, icon, place) in placed {
            let isBeforeTitle = place == .beforeTitle, isBordered = place != .atEnd
            if item.isNavigational != isBeforeTitle { item.isNavigational = isBeforeTitle }
            if icon.symbol != nil, item.isBordered != isBordered { item.isBordered = isBordered }
        }
    }

    /// At the right end and above the list, the icons for the list go away with it, but Customize
    /// Toolbar has them all, to be moved.
    private func followList() {
        guard let separator = toolbar.items.lazy.compactMap({ $0 as? NSTrackingSeparatorToolbarItem }).first else { return }
        if let split = window?.contentView.flatMap(Self.split), separator.splitView !== split {
            separator.splitView = split
        }
        let isAway = model?.sidebarVisibility == .detailOnly && !toolbar.customizationPaletteIsRunning
        for (_, item, icon, place) in placed {
            if place == .aboveList { seenAboveList.add(item) }
            let hides = isAway && place != .beforeTitle && ToolbarIcon.forList.contains(icon)
            if item.isHidden != hides { item.isHidden = hides }
        }
    }

    /// An icon moved into the bar from above the list: macOS still draws it as it did there,
    /// outside the oval it shares now, while a new one is drawn right. It is put in the other
    /// windows too, so not while one of them has Customize Toolbar open.
    private func renewMoved() {
        guard !NSApp.windows.contains(where: { $0.toolbar?.customizationPaletteIsRunning == true }) else { return }
        for (index, item, _, place) in placed where place != .aboveList && seenAboveList.contains(item) {
            toolbar.removeItem(at: index)
            toolbar.insertItem(withItemIdentifier: item.itemIdentifier, at: index)
        }
    }

    /// The list and what is beside it.
    private static func split(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        for subview in view.subviews {
            if let split = split(in: subview) { return split }
        }
        return nil
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator] + ToolbarIcon.atFirst.map(\.id)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator] + ToolbarIcon.allCases.map(\.id) + [.flexibleSpace]
    }

    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        [.toggleSidebar, .sidebarTrackingSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard let model, let icon = ToolbarIcon(rawValue: id.rawValue) else { return nil }
        let item: NSToolbarItem
        switch icon {
        case .newConnection:
            // A click makes an RDP connection, as it always has; the arrow has the rest.
            let button = NSMenuToolbarItem(itemIdentifier: id)
            button.menu = newConnectionMenu()
            button.autovalidates = false
            item = button
        case .quickConnect:
            item = NSToolbarItem(itemIdentifier: id)
            item.view = NSHostingView(rootView: QuickConnectOval().environmentObject(model))
            // Not in the oval it would share with its neighbours, nor as a word in the » menu,
            // where a field is of no use.
            item.isBordered = false
            item.menuFormRepresentation = nil
        default:
            item = NSToolbarItem(itemIdentifier: id)
        }
        if let symbol = icon.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isBordered = true
            item.target = self
            item.action = #selector(press(_:))
        }
        name(item)
        return item
    }

    /// macOS asks this at every move of the mouse, so it is told what was found out in update(),
    /// when something last changed.
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        item.icon.map(working.contains) ?? true
    }

    /// The kinds under New connection, there or in the copy that the » menu keeps of them.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let isKind = item.action == #selector(addConnection(_:)) || item.action == #selector(addFolder(_:))
        return !isKind || working.contains(.newConnection)
    }

    /// The one item macOS makes itself: its action would go to whatever has the keyboard.
    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem,
              item.itemIdentifier == .toggleSidebar else { return }
        item.target = self
        item.action = #selector(toggleList(_:))
    }

    // MARK: - Pressed

    @objc private func press(_ item: NSToolbarItem) {
        guard let model else { return }
        item.icon?.action(in: model)?()
    }

    /// Named by its type in the menu.
    @objc private func addConnection(_ item: NSMenuItem) {
        model?.addConnection(type: item.title)
    }

    @objc private func addFolder(_ sender: Any?) {
        model?.addFolder()
    }

    @objc private func toggleList(_ sender: Any?) {
        guard let model else { return }
        withAnimation {
            model.sidebarVisibility = model.sidebarVisibility == .detailOnly ? .all : .detailOnly
        }
    }
}

private extension ToolbarIcon {
    var id: NSToolbarItem.Identifier { .init(rawValue) }
}

private extension NSToolbarItem {
    var icon: ToolbarIcon? { ToolbarIcon(rawValue: itemIdentifier.rawValue) }
}

/// mRemoteNG's Quick Connect: a host, connected to without saving it. macOS 26 puts neighbouring
/// buttons into one shared oval; this has its own, apart from them.
private struct QuickConnectOval: View {
    @ObservedObject private var language = LanguageManager.shared

    var body: some View {
        QuickConnectBar()
            .id(language.choice)
            .fixedSize()
            .padding(.horizontal, 8)
            // As tall as the shared ovals beside it (37 points).
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
    }
}
