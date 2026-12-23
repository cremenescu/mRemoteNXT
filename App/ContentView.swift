// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import MRNGCore
import UniformTypeIdentifiers

extension MRNGNode {
    var sfSymbol: String { iconInfo.symbol }

    /// Map an mRemoteNG icon name -> (SF Symbol, color). Falls back per-protocol.
    var iconInfo: (symbol: String, color: Color) {
        if isContainer { return ("folder.fill", .accentColor) }
        switch icon {
        case "Windows":         return ("pc", .blue)
        case "Linux":           return ("terminal", .teal)
        case "SSH":             return ("terminal", .green)
        case "Switch":          return ("network", .indigo)
        case "Firewall":        return ("flame", .red)
        case "Virtual Machine": return ("macwindow", .purple)
        case "Terminal Server": return ("display", .blue)
        case "Router":          return ("network", .green)
        case "SharePoint":      return ("square.grid.2x2", .teal)
        case "Backup":          return ("externaldrive", .brown)
        case "Web Server":      return ("globe", .blue)
        case "Build Server":    return ("hammer", .orange)
        case "ESX":             return ("square.stack.3d.up.fill", .purple)
        case "Workstation":     return ("desktopcomputer", .gray)
        case "Database":        return ("cylinder.split.1x2", .brown)
        case "WiFi":            return ("wifi", .blue)
        case "Remote Desktop":  return ("display", .blue)
        case "Anti Virus":      return ("shield", .green)
        default:                return protocolIcon
        }
    }

    private var protocolIcon: (symbol: String, color: Color) { Self.icon(forProtocol: protocolType) }

    static func icon(forProtocol protocolType: String) -> (symbol: String, color: Color) {
        switch protocolType {
        case "SSH1", "SSH2": return ("terminal", .green)
        case "Telnet":       return ("terminal", .orange)
        case "RDP":          return ("display", .blue)
        case "HTTP", "HTTPS":return ("globe", .blue)
        case "VNC":          return ("rectangle.on.rectangle", .purple)
        case "IntApp":       return ("app.badge", .gray)
        default:             return ("network", .secondary)
        }
    }
}

struct ConnectedBadgeView: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.green)
                .frame(width: 8, height: 8)
                .shadow(color: .black.opacity(0.3), radius: 0.5, x: 0, y: 0.5)
            Image(systemName: "play.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
                .frame(width: 3.5, height: 3.5)
                .offset(x: 0.3)
        }
    }
}

struct ClassicToggleBox: View {
    let isExpanded: Bool
    let action: () -> Void
    
    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(NSColor.textBackgroundColor))
                .frame(width: 9, height: 9)
                .border(Color.primary.opacity(0.25), width: 1)

            Rectangle()
                .fill(Color.primary.opacity(0.6))
                .frame(width: 5, height: 1)

            if !isExpanded {
                Rectangle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 1, height: 5)
            }
        }
        .frame(width: 16, height: 16)
        .contentShape(Rectangle())
        .onTapGesture {
            action()
        }
    }
}

struct TreeColumnView: View {
    let targetDepth: Int
    let rowHeight: CGFloat
    let type: ColumnType
    var isFirstRootAtDepth0: Bool = false
    
    enum ColumnType {
        case empty
        case vertical
        case parent(hasBelow: Bool)
        case leaf(hasBelow: Bool)
        case toggle(isExpanded: Bool, hasBelow: Bool, action: () -> Void)
    }
    
    private var lineColor: Color {
        Color.primary.opacity(0.18)
    }
    
    var body: some View {
        ZStack {
            switch type {
            case .empty:
                Color.clear
            case .vertical:
                Rectangle()
                    .fill(lineColor)
                    .frame(width: 1)
            case .parent(let hasBelow):
                if !isFirstRootAtDepth0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                }

                if hasBelow {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }

                if targetDepth >= 0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 8, height: 1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            case .leaf(let hasBelow):

                if !isFirstRootAtDepth0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                }

                if hasBelow {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }

                Rectangle()
                    .fill(lineColor)
                    .frame(width: 12, height: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(x: 8)
            case .toggle(let isExpanded, let hasBelow, let action):

                if !isFirstRootAtDepth0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                }

                if hasBelow {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }

                if targetDepth > 0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 8, height: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                
                ClassicToggleBox(isExpanded: isExpanded, action: action)
            }
        }
        .frame(width: 16)
        .frame(height: rowHeight)
    }
}


/// One level of the Move to / Copy to cascade: the destination itself, then a submenu per
/// child folder. Recursive, so the menu has the shape of the tree and each level stays
/// short however deep the tree gets.
///
/// The recursion goes through AnyView on purpose. A view whose body mentions its own type
/// has no finite type for the compiler to infer; erasing the child breaks that cycle, and
/// a context menu is nowhere near hot enough for the box to matter.
struct FolderDestinationMenu: View {
    @EnvironmentObject var model: AppModel
    /// The nodes being sent somewhere: one row, or the whole selection.
    let nodes: [MRNGNode]
    /// Where this level of the menu points; nil is the root of the tree.
    let folder: MRNGNode?
    let isCopy: Bool

    private var children: [MRNGNode] {
        guard let folder else { return model.destinationFolders(excluding: nodes) }
        return model.destinationFolders(under: folder, excluding: nodes)
    }

    /// Moving nodes into the folder they already sit in is not a move. Copying into it is
    /// perfectly meaningful, though — that is what duplicating is.
    private var alreadyHere: Bool { !isCopy && nodes.allSatisfy { $0.parent === folder } }

    var body: some View {
        Button(label) { apply() }
            .disabled(alreadyHere)
        if !children.isEmpty {
            Divider()
            ForEach(children, id: \.id) { child in
                Menu(child.name) {
                    AnyView(FolderDestinationMenu(nodes: nodes, folder: child, isCopy: isCopy))
                }
            }
        }
    }

    private var label: String {
        if folder == nil { return t(isCopy ? "Context.CopyToRoot" : "Context.MoveToRoot") }
        return t(isCopy ? "Context.CopyHere" : "Context.MoveHere")
    }

    private func apply() {
        if isCopy { model.copy(nodes, toFolder: folder) }
        else { model.move(nodes, toFolder: folder) }
    }
}

/// The menu of a row that is part of a selection of several rows: what can be done to
/// all of them at once. Its body runs only for selected rows, so working the selection
/// out here costs nothing for the rest of the list.
struct SelectionMenuItems: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let nodes = model.selectedNodesInOrder()
        Menu(t("Context.MoveTo")) {
            FolderDestinationMenu(nodes: nodes, folder: nil, isCopy: false)
        }
        Menu(t("Context.CopyTo")) {
            FolderDestinationMenu(nodes: nodes, folder: nil, isCopy: true)
        }
        Divider()
        Button(String(format: t("Context.NewFolderWithSelection"), nodes.count)) {
            model.newFolder(containing: nodes)
        }
    }
}

/// The connection types to create, one menu item each, with the icon they get in the sidebar.
struct NewConnectionTypeItems: View {
    let create: (String) -> Void

    var body: some View {
        ForEach(AppModel.newConnectionTypes, id: \.self) { type in
            Button { create(type) } label: {
                Label { Text(type) } icon: { Image(nsImage: Self.icon(type)) }
            }
        }
    }

    /// Drawn in its color beforehand: a menu shows a plain symbol in the text color.
    private static func icon(_ type: String) -> NSImage {
        let info = MRNGNode.icon(forProtocol: type)
        let image = NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [NSColor(info.color)])) ?? NSImage()
        image.isTemplate = false
        return image
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var lang: LanguageManager

    var body: some View {
        NavigationSplitView(columnVisibility: $model.sidebarVisibility) {
            sidebar
                .frame(minWidth: 280)
        } detail: {
            detail
        }
        // The tab preview is drawn into this window rather than in a popover. A popover is a
        // window of its own that becomes key: the next click on a tab only brought this
        // window back, and the session lost the keyboard while it was open.
        .coordinateSpace(name: TabHoverPreview.space)
        .overlay(alignment: .topLeading) {
            if let preview = model.tabPreview {
                SessionPreviewView(sessionID: preview.id)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    .shadow(radius: 8, y: 2)
                    .offset(x: max(8, preview.anchor.minX), y: preview.anchor.maxY + 6)
                    .allowsHitTesting(false)
            }
        }
        // Customizable: every item carries a stable id, so macOS offers View > Customize
        // Toolbar and remembers what was put where, per window. The default layout is the
        // one that was hardcoded before, so nothing moves until it is moved on purpose.
        .toolbar(id: "main") {
            ToolbarItem(id: "newConnection", placement: .navigation) {
                // A click makes an RDP connection, as it always has; the arrow has the rest.
                Menu {
                    NewConnectionTypeItems { model.addConnection(type: $0) }
                } label: {
                    Label(t("Toolbar.NewConnection"), systemImage: "plus.rectangle")
                } primaryAction: {
                    model.addConnection()
                }
                .help(t("Toolbar.NewConnection"))
            }
            ToolbarItem(id: "newFolder", placement: .navigation) {
                Button { model.addFolder() } label: {
                    Label(t("Toolbar.NewFolder"), systemImage: "folder.badge.plus")
                }
                .help(t("Toolbar.NewFolder"))
            }
            ToolbarItem(id: "save", placement: .navigation) {
                Button { model.save() } label: {
                    Label(t("Toolbar.Save"),
                          systemImage: model.dirty ? "square.and.arrow.down.fill" : "square.and.arrow.down")
                }
                .help(t("Toolbar.Save"))
                .disabled(!model.dirty)
            }
            ToolbarItem(id: "expandAll", placement: .navigation) {
                Button { model.expandAll() } label: {
                    Label(t("Toolbar.ExpandAll"), systemImage: "arrow.up.backward.and.arrow.down.forward")
                }
                .help(t("Toolbar.ExpandAll"))
            }
            ToolbarItem(id: "collapseAll", placement: .navigation) {
                Button { model.collapseAll() } label: {
                    Label(t("Toolbar.CollapseAll"), systemImage: "arrow.down.forward.and.arrow.up.backward")
                }
                .help(t("Toolbar.CollapseAll"))
            }
            ToolbarItem(id: "sort", placement: .navigation) {
                Button { model.sortAlphabetical() } label: {
                    Label(t("Toolbar.SortAlphabetical"), systemImage: "arrow.up.arrow.down")
                }
                .help(t("Toolbar.SortAlphabetical"))
            }
            ToolbarItem(id: "edit", placement: .navigation) {
                Button { if model.selectedNodeID != nil { model.editorVisible = true } } label: {
                    Label(t("Toolbar.EditSelected"), systemImage: "slider.horizontal.3")
                }
                .help(t("Toolbar.EditSelected"))
                .disabled(model.selectedNodeID == nil)
            }
            // mRemoteNG's Quick Connect: a host, connected to without saving it. macOS 26 puts
            // neighbouring items into one shared oval; this one leaves it and gets its own,
            // apart from the buttons.
            ToolbarItem(id: "quickConnect", placement: .navigation) {
                QuickConnectBar()
                    .fixedSize()
                    .padding(.horizontal, 8)
                    // As tall as the shared ovals beside it (37 points).
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        // The window title is SwiftUI's to own. It used to be poked straight onto the
        // NSWindow from WindowChrome, which raced with this modifier — an empty title set
        // by SwiftUI could land after the file name and wipe it, which is exactly what
        // happened once every window started updating far more often.
        .navigationTitle(model.fileURL?.lastPathComponent ?? "mRemoteNXT")
        .navigationSubtitle(model.fileURL.map {
            ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        } ?? "")
        // Gives the proxy icon, so Cmd- or right-clicking the title shows the full path —
        // the quick way to tell apart several confCons.xml files in different folders.
        .navigationDocument(model.fileURL ?? URL(fileURLWithPath: "/"))
        .id(lang.choice) // force whole tree rebuild on language switch
        .confirmationDialog(
            String(format: t("Delete.Title"), model.pendingDelete?.name ?? ""),
            isPresented: Binding(get: { model.pendingDelete != nil },
                                 set: { if !$0 { model.pendingDelete = nil } }),
            presenting: model.pendingDelete
        ) { node in
            Button(t("Delete.Confirm"), role: .destructive) { model.deleteNode(node); model.pendingDelete = nil }
            Button(t("Delete.Cancel"), role: .cancel) { model.pendingDelete = nil }
        } message: { node in
            Text(node.isContainer ? t("Delete.Folder") : t("Delete.Connection"))
        }
        // Locked file: ask for the passphrase before anything tries to use a password.
        .sheet(item: $model.needsMasterPassword) { url in
            UnlockSheet(fileURL: url).environmentObject(model)
        }
        .sheet(isPresented: $model.editorVisible, onDismiss: { model.editorDismissed() }) {
            if let id = model.selectedNodeID, model.node(byID: id) != nil {
                EditorSheet(nodeID: id).environmentObject(model)
            } else {
                // Never present an empty sheet: without content it has no buttons and
                // can't be dismissed.
                VStack(spacing: 14) {
                    Text(t("Placeholder.SelectToEdit"))
                    Button(t("Delete.Cancel")) { model.editorVisible = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(30)
            }
        }
    }

    @ViewBuilder private var sidebar: some View {
        if model.doc != nil {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    List {
                        ForEach(model.visibleRows()) { row in
                            TreeRow(row: row)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, model.rowHeight)
                    // The rows take their clicks with a tap gesture and never the keyboard:
                    // without this the search, Quick Connect or a field of the panel kept
                    // the caret through a click on the tree.
                    .background(EndsTextEditingOnClick())
                    // "Reveal in sidebar" sets scrollTarget; FlatRow.id is the node id, so
                    // the proxy can reach it. Cleared async so revealing the same node twice
                    // still registers as a change.
                    .onChange(of: model.scrollTarget) { _, target in
                        guard let target else { return }
                        withAnimation { proxy.scrollTo(target, anchor: .center) }
                        DispatchQueue.main.async { model.scrollTarget = nil }
                    }
                }
                .searchable(text: $model.searchText, placement: .sidebar, prompt: Text(t("Search.Placeholder")))
                .contextMenu {
                    Menu(t("Toolbar.NewConnection")) {
                        NewConnectionTypeItems { type in
                            model.selectedNodeID = nil
                            model.addConnection(type: type)
                        }
                    }
                    Button(t("Toolbar.NewFolder")) {
                        model.selectedNodeID = nil
                        model.addFolder()
                    }
                }
                .frame(maxHeight: .infinity)

                // Read-only status bar with Host/User/Pass + click-to-copy.
                ConnectionStatusBar()
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "tray")
                    .font(.largeTitle).foregroundStyle(.secondary)
                Text(model.loadError ?? t("Placeholder.NoFile"))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(t("Menu.NewFile")) { model.newDocumentPanel() }
                    Button(t("Menu.OpenFile")) { model.openFilePanel() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding()
        }
    }

    @ViewBuilder private var detail: some View {
        VStack(spacing: 0) {
            if !model.sessions.isEmpty && !model.tabBarsHidden {
                // The panel switcher is where you are, not a tool, so it lives in the
                // content and not in the toolbar. It used to sit in the toolbar's principal
                // slot, and macOS folded it into the overflow chevron as soon as the other
                // items needed the room — with a dozen panels that was always — where it
                // rendered as one greyed-out name. A window with 54 tabs across 12 panels
                // then showed the two of the current panel and no way to the rest.
                PanelTabBar()
                Divider()
                SessionTabBar()
                Divider()
            }
            ZStack {
                // Sessions stay alive in the hierarchy -> the ssh process doesn't restart when switching tabs.
                ForEach(model.sessions) { session in
                    SessionView(session: session,
                                isActive: session.id == model.selectedSessionID,
                                fontSize: model.terminalFontSize)
                        .opacity(session.id == model.selectedSessionID ? 1 : 0)
                        .allowsHitTesting(session.id == model.selectedSessionID)
                }
                if model.selectedSessionID == nil {
                    placeholder
                }
            }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "rectangle.connected.to.line.below")
                .font(.system(size: 40)).foregroundStyle(.secondary)
            Text(t("Placeholder.SelectConnection"))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TreeRow: View {
    @EnvironmentObject var model: AppModel
    let row: FlatRow
    @State private var hovering = false
    @State private var rowHeight: CGFloat = 26

    private var isDropInto: Bool {
        model.dropIndicator?.id == row.node.id && model.dropIndicator?.pos == .into
    }
    private var rowFill: Color {
        if model.selectedNodeIDs.contains(row.node.id) { return Color.accentColor.opacity(0.22) }
        if isDropInto { return Color.accentColor.opacity(0.30) }
        if hovering { return Color.primary.opacity(0.07) }
        return .clear
    }

    var body: some View {
        let node = row.node
        HStack(spacing: 0) {
            // Tree guide lines (like mRemoteNG on Windows).
            ForEach(0...row.depth, id: \.self) { i in
                let isFirstRootAtDepth0 = (i == 0 && row.node.id == model.doc?.roots.first?.id)
                if i < row.depth {
                    let hasBelow = hasSubsequentSiblings(for: node, atDepth: i, currentDepth: row.depth, doc: model.doc)
                    TreeColumnView(targetDepth: i, rowHeight: CGFloat(model.rowHeight), type: hasBelow ? .vertical : .empty, isFirstRootAtDepth0: isFirstRootAtDepth0)
                } else {
                    let hasBelow = hasSubsequentSiblings(for: node, atDepth: i, currentDepth: row.depth, doc: model.doc)
                    if node.isContainer {
                        TreeColumnView(targetDepth: i, rowHeight: CGFloat(model.rowHeight), type: .toggle(isExpanded: model.expandedIDs.contains(node.id), hasBelow: hasBelow) {
                            model.toggleExpanded(node.id)
                        }, isFirstRootAtDepth0: isFirstRootAtDepth0)
                    } else {
                        TreeColumnView(targetDepth: i, rowHeight: CGFloat(model.rowHeight), type: .leaf(hasBelow: hasBelow), isFirstRootAtDepth0: isFirstRootAtDepth0)
                    }
                }
            }
            
            NodeRow(node: node)
                .padding(.leading, 4)
            
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: model.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(rowFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.accentColor, lineWidth: isDropInto ? 1.5 : 0)
                )
        )
        .background(
            GeometryReader { g in
                Color.clear.onAppear { rowHeight = g.size.height }
                    .onChange(of: g.size.height) { _, h in rowHeight = h }
            }
        )
        .overlay(alignment: .top) {
            if model.dropIndicator?.id == node.id && model.dropIndicator?.pos == .above {
                insertionLine
            }
        }
        .overlay(alignment: .bottom) {
            if model.dropIndicator?.id == node.id && model.dropIndicator?.pos == .below {
                insertionLine
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            // A tap gesture carries no modifiers; the keys held while it fires are the ones
            // that were held for the click.
            let keys = NSEvent.modifierFlags
            model.selectInSidebar(node, toggle: keys.contains(.command), range: keys.contains(.shift))
        }
        .contextMenu {
            if model.isInMultipleSelection(node) {
                SelectionMenuItems()
            } else {
                rowMenuItems(node)
            }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            model.selectedNodeID = node.id
            if node.isContainer { model.toggleExpanded(node.id) }
            else { model.connect(node) }
        })
        .onDrag {
            // Ids one per line, in sidebar order: a whole selection travels as one drag.
            let ids = model.dragNodes(from: node).map(\.id).joined(separator: "\n")
            return NSItemProvider(object: ids as NSString)
        } preview: {
            HStack(spacing: 6) {
                Image(systemName: node.iconInfo.symbol).foregroundStyle(node.iconInfo.color)
                Text(node.name)
                if model.isInMultipleSelection(node) {
                    Text(String(format: t("Drag.MoreItems"), model.selectedNodeIDs.count - 1))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .onDrop(of: [.text], delegate: RowDropDelegate(node: node, rowHeight: rowHeight, model: model))
    }

    /// The menu of a row on its own.
    @ViewBuilder private func rowMenuItems(_ node: MRNGNode) -> some View {
        Button(t("Context.Edit")) {
            model.selectedNodeID = node.id
            model.editorVisible = true
        }
        .keyboardShortcut(.return)
        Divider()
        if !node.isContainer {
            connectItems(node)
            if node.protocolType.hasPrefix("SSH") {
                Button(t("Context.SFTP")) { model.openSFTP(node) }
            }
            if !model.externalTools.isEmpty {
                Menu(t("Context.ExternalToolsSubmenu")) {
                    ForEach(model.externalTools) { tool in
                        Button(tool.name) { model.runTool(tool, on: node) }
                    }
                }
            }
            Divider()
        }
        Menu(t("Context.MoveTo")) {
            FolderDestinationMenu(nodes: [node], folder: nil, isCopy: false)
        }
        Menu(t("Context.CopyTo")) {
            FolderDestinationMenu(nodes: [node], folder: nil, isCopy: true)
        }
        Divider()
        Menu(t("Context.NewConnectionHere")) {
            NewConnectionTypeItems { type in
                model.selectedNodeID = node.id
                model.addConnection(type: type)
            }
        }
        Button(t("Context.NewFolderHere")) { model.selectedNodeID = node.id; model.addFolder() }
        Button(t("Context.Duplicate")) { model.duplicateNode(node) }
        Divider()
        Button(t("Context.Delete"), role: .destructive) { model.pendingDelete = node }
    }

    /// Connect, or for a connection that already has a tab every way to open it, each under its
    /// own name. A double-click does the one picked in Settings.
    @ViewBuilder private func connectItems(_ node: MRNGNode) -> some View {
        let tabs = model.tabs(of: node)
        if let live = tabs.live {
            Button(t("Context.SwitchToTab")) { model.showSession(live.id) }
        }
        if let ended = tabs.ended {
            Button(t("Context.ReconnectInTab")) { model.reconnect(ended) }
        }
        Button(t(tabs.live == nil && tabs.ended == nil ? "Context.Connect" : "Context.ConnectNewTab")) {
            model.connect(node, newTab: true)
        }
    }

    private var insertionLine: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(height: 2)
            .overlay(alignment: .leading) {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6).offset(x: -2)
            }
            .padding(.leading, CGFloat(row.depth) * 16 + 18)
            .allowsHitTesting(false)
    }

    private func hasSubsequentSiblings(for node: MRNGNode, atDepth targetDepth: Int, currentDepth: Int, doc: ConfCons?) -> Bool {
        guard let doc = doc else { return false }
        var cur = node
        var d = currentDepth
        while d > targetDepth {
            guard let p = cur.parent else { return false }
            cur = p
            d -= 1
        }
        
        if let parent = cur.parent {
            if let idx = parent.children.firstIndex(where: { $0 === cur }) {
                return idx < parent.children.count - 1
            }
        } else {
            if let idx = doc.roots.firstIndex(where: { $0 === cur }) {
                return idx < doc.roots.count - 1
            }
        }
        return false
    }
}

/// Drop with positioning (above / below / into folder) based on cursor location.
struct RowDropDelegate: DropDelegate {
    let node: MRNGNode
    let rowHeight: CGFloat
    let model: AppModel

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.text]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let y = info.location.y
        let pos: DropPos
        if node.isContainer {
            if y < rowHeight * 0.25 { pos = .above }
            else if y > rowHeight * 0.75 { pos = .below }
            else { pos = .into }
        } else {
            pos = y < rowHeight * 0.5 ? .above : .below
        }
        model.setDropIndicator(DropIndicator(id: node.id, pos: pos))
        return DropProposal(operation: .move) // cursor "mutare", nu "+"
    }

    func dropExited(info: DropInfo) {
        if model.dropIndicator?.id == node.id { model.clearDropIndicator() }
    }

    func performDrop(info: DropInfo) -> Bool {
        let pos = model.dropIndicator?.pos ?? .into
        model.clearDropIndicator()
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        let target = node
        provider.loadObject(ofClass: NSString.self) { obj, _ in
            guard let text = obj as? String else { return }
            let ids = text.split(separator: "\n").map(String.init)
            DispatchQueue.main.async {
                model.performMove(draggedIDs: ids, target: target, pos: pos)
            }
        }
        return true
    }
}

/// Icon for a node: folder for containers, the real mRemoteNG icon per the Icon attribute,
/// falling back to an SF Symbol based on the protocol.
struct NodeIconView: View {
    // Pass values (not the node object) so SwiftUI re-renders on icon change.
    let isContainer: Bool
    let iconName: String
    let fallbackSymbol: String
    let fallbackColor: Color

    init(node: MRNGNode) {
        isContainer = node.isContainer
        iconName = node.icon
        let info = node.iconInfo
        fallbackSymbol = info.symbol
        fallbackColor = info.color
    }

    var body: some View {
        if isContainer {
            Image(systemName: "folder.fill").resizable().scaledToFit().foregroundStyle(Color.accentColor)
        } else if let img = IconLibrary.image(iconName) {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
        } else {
            Image(systemName: fallbackSymbol).resizable().scaledToFit().foregroundStyle(fallbackColor)
        }
    }
}

struct NodeRow: View {
    @EnvironmentObject var model: AppModel
    let node: MRNGNode
    
    private var isConnected: Bool {
        model.sessions.contains { $0.node.id == node.id }
    }
    
    var body: some View {
        HStack(spacing: 6) {
            NodeIconView(node: node)
                .frame(width: 16, height: 16)
                .overlay(alignment: .bottomTrailing) {
                    if isConnected {
                        // Keep the badge inside the icon's 16x16 footprint so it
                        // never gets clipped or overlaps the next row at small
                        // row heights.
                        ConnectedBadgeView()
                    }
                }
            Text(node.name)
                .font(.system(size: model.uiFontSize))
                .lineLimit(1)
            if !node.isContainer && model.showProtocol {
                Spacer(minLength: 4)
                Text(node.protocolType)
                    .font(.system(size: max(9, model.uiFontSize - 4)))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct PanelTabBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.panels(), id: \.self) { panel in
                    Button { model.selectPanel(panel) } label: {
                        HStack(spacing: 6) {
                            Text(panel)
                                .font(.callout)
                                .fontWeight(panel == model.selectedPanel ? .semibold : .regular)
                            // How many tabs wait behind each name: a dozen panels are a lot
                            // of doors, and the number says which are worth opening.
                            Text("\(model.sessions(inPanel: panel).count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(panel == model.selectedPanel ? Color.accentColor.opacity(0.22) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
        }
        .background(.bar)
    }
}

/// Measured frame of every tab, in the tab bar's coordinate space. The drag gesture needs
/// them to tell which tab the pointer is over — the same job DockPanelSuite's hit-testing
/// does on Windows.
private struct TabFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct SessionTabBar: View {
    @EnvironmentObject var model: AppModel
    @State private var frames: [UUID: CGRect] = [:]

    static let space = "mrnxt.tabbar"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.sessions(inPanel: model.selectedPanel)) { session in
                        SessionTabView(session: session, frames: frames)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .coordinateSpace(name: Self.space)
                .onPreferenceChange(TabFramesKey.self) { frames = $0 }
                // The reorder must land in one frame, and no ambient animation (the
                // scroll-into-view one below) may adopt it.
                .animation(nil, value: model.sessions.map(\.id))
            }
            // Opening a connection from the sidebar selects its tab, but with enough tabs
            // open that tab can be off-screen — it was selected and invisible until you
            // scrolled the bar by hand. Bring it into view whenever the selection changes.
            .onChange(of: model.selectedSessionID) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
            .onAppear {
                if let id = model.selectedSessionID { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

/// One tab.
///
/// Reordering is driven by a DragGesture, not by `.onDrag`/`.onDrop`. Those are the system
/// drag-and-drop machinery, and they brought overlapping drop targets that swallowed drops,
/// a snapshot preview drawn over the bar, and no reliable cancel callback. mRemoteNG hits
/// the same problem on Windows and solves it the same way: DockPanelSuite never calls
/// DoDragDrop, it captures the mouse and tracks the moves itself.
struct SessionTabView: View {
    @EnvironmentObject var model: AppModel
    let session: Session
    let frames: [UUID: CGRect]
    @State private var dragX: CGFloat = 0

    private var isDragging: Bool { model.draggingSessionID == session.id }
    private var showsMarker: Bool { model.tabDropTargetID == session.id && !isDragging }

    var body: some View {
        HStack(spacing: 6) {
            TabIconView(session: session, state: model.sessionStates[session.id])
            Text(session.title).lineLimit(1)
            Button {
                model.closeSession(session.id)
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(session.id == model.selectedSessionID
                    ? Color.accentColor.opacity(0.22) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        // Insertion marker on the edge the tab would land on.
        .overlay(alignment: model.tabDropBefore ? .leading : .trailing) {
            if showsMarker {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.accentColor)
                    .frame(width: 2)
                    .padding(.vertical, 2)
            }
        }
        // Report this tab's frame so the gesture can hit-test against it.
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: TabFramesKey.self,
                    value: [session.id: geo.frame(in: .named(SessionTabBar.space))])
            }
        )
        // The tab follows the pointer. .offset only moves the drawing, so the bar's layout
        // stays put and nothing reflows mid-drag.
        .offset(x: isDragging ? dragX : 0)
        .opacity(isDragging ? 0.75 : 1)
        .zIndex(isDragging ? 1 : 0)
        .modifier(TabHoverPreview(sessionID: session.id, enabled: model.tabHoverPreview))
        .onTapGesture {
            model.hideTabPreview()
            model.selectedSessionID = session.id
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(SessionTabBar.space))
                .onChanged { value in
                    if model.draggingSessionID != session.id { model.draggingSessionID = session.id }
                    dragX = value.translation.width
                    model.updateTabDrop(pointerX: value.location.x, frames: frames,
                                        dragged: session.id)
                }
                .onEnded { _ in
                    dragX = 0
                    model.commitTabDrop()
                }
        )
        // In groups: what the protocol offers, the saved connection, the tab. Closing comes
        // last, on its own, away from Reconnect, where a slipped click used to land on it.
        .contextMenu {
            Button(t("Context.Reconnect")) { model.reconnect(session) }
            if hasProtocolItems {
                Divider()
                protocolItems
            }
            if hasConnectionItems {
                Divider()
                // A tab opened from an .rdp file or an rdp:// link has no connection in the
                // configuration: nothing to edit, nothing to show in the sidebar.
                if !session.temporary {
                    Button(t("Context.EditConnection")) {
                        // Selects it in the sidebar too, so it's clear which one is edited.
                        model.selectedNodeID = session.node.id
                        model.editorVisible = true
                    }
                    Button(t("Context.RevealInSidebar")) { model.revealInSidebar(session.node) }
                }
                if copiesPassword {
                    Button(t("Context.CopyPassword")) { model.copyPassword(session) }
                }
            }
            Divider()
            Button(t("Context.RenameTab")) { model.promptAndRename(session) }
            Button(t("Context.DuplicateTab")) { model.duplicate(session) }
            Divider()
            Button(t("Context.Disconnect")) { model.closeSession(session.id) }
            Button(t("Context.DisconnectOthers")) { model.closeOtherSessions(keeping: session) }
                .disabled(model.sessions(inPanel: session.panel).count < 2)
        }
    }

    private var copiesPassword: Bool {
        !session.password.isEmpty || (!session.temporary && session.node.usesOnePassword)
    }

    private var hasConnectionItems: Bool { !session.temporary || copiesPassword }

    private var hasProtocolItems: Bool {
        [.rdp, .vnc, .ssh].contains(session.kind) || !model.externalTools.isEmpty
    }

    /// The protocol's own commands, then what the sidebar's menu offers for the connection.
    @ViewBuilder private var protocolItems: some View {
        switch session.kind {
        case .rdp:
            Button(t("Context.SendCtrlAltDel")) { model.sendCtrlAltDel(session) }
            Button(t("Context.ConnectionInfo")) { ConnectionInfoWindow.show(session) }
            fullScreenToggle
        case .vnc:
            Button(t("Context.SendCtrlAltDel")) { model.sendCtrlAltDel(session) }
                .disabled(session.vncViewOnlyNow)
            fullScreenToggle
            // For this tab only; the connection's own value stays in the editor.
            Toggle(t("Context.VNCScale"), isOn: Binding(
                get: { session.vncFitsNow }, set: { model.setVNCFits(session, $0) }))
            Toggle(t("Context.VNCViewOnly"), isOn: Binding(
                get: { session.vncViewOnlyNow }, set: { model.setVNCViewOnly(session, $0) }))
        case .ssh:
            Button(t("Context.SFTP")) { model.openSFTP(session.node) }
        default:
            EmptyView()
        }
        if !model.externalTools.isEmpty {
            Menu(t("Context.ExternalToolsSubmenu")) {
                ForEach(model.externalTools) { tool in
                    Button(tool.name) { model.runTool(tool, on: session.node) }
                }
            }
        }
    }

    /// The session alone in full screen, in a Space of its own (SessionFullScreen).
    private var fullScreenToggle: some View {
        Toggle(t("Context.FullScreen"), isOn: Binding(
            get: { model.fullScreenSessionIDs.contains(session.id) },
            set: { model.setFullScreen(session, $0) }))
    }
}

/// A tab's icon, with a light on its corner, where the sidebar has its sign: green while the
/// session is connected, yellow while it connects, red once it has ended.
struct TabIconView: View {
    let session: Session
    let state: SessionState?
    @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColor

    var body: some View {
        let icon = NodeIconView(node: session.node).frame(width: 14, height: 14)
        if session.kind.hasLight, let state {
            icon
                // A gap around the light, cut out of the icon: whatever color the tab has shows
                // through it. In plain black, as the default color is not fully opaque.
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(.black).frame(width: 11, height: 11).offset(x: 4.5, y: 4.5)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
                .overlay(alignment: .bottomTrailing) {
                    light(state).frame(width: 8, height: 8).offset(x: 3, y: 3)
                }
                .help(state.label(for: session.kind))
                .accessibilityElement()
                .accessibilityLabel(state.label(for: session.kind))
        } else {
            icon
        }
    }

    @ViewBuilder private func light(_ state: SessionState) -> some View {
        switch state {
        case .connecting: Circle().fill(.yellow)
        case .connected: Circle().fill(.green)
        case .ended:
            // Red and green are the pair most often confused, so without color it is hollow.
            if withoutColor { Circle().strokeBorder(.red, lineWidth: 2) } else { Circle().fill(.red) }
        }
    }
}

struct SessionView: View {
    @EnvironmentObject var model: AppModel
    let session: Session
    var isActive: Bool = false
    var fontSize: Double = 13
    var body: some View {
        switch session.logonState {
        case .ready: content
        case .reading: LogonWaitingView(session: session)
        case .failed(let failure): LogonFailedView(session: session, failure: failure)
        }
    }

    @ViewBuilder private var content: some View {
        switch session.kind {
        case .ssh, .telnet, .sftp, .externalTool:
            TerminalContainer(
                session: session,
                isActive: isActive,
                fontSize: fontSize,
                theme: model.terminalTheme,
                cursorBlinkSpeed: model.cursorBlinkSpeed,
                optionAsMetaKey: model.optionAsMetaKey,
                scrollbackLines: model.scrollbackLines,
                onTitleChange: { newTitle in
                    model.updateTitleFromTerminal(session.id, newTitle)
                },
                onConnected: { model.sessionConnected(session.id) },
                onEnded: { clean in
                    model.sessionEnded(session.id)
                    if model.closesTab(of: session.kind, clean: clean) { model.closeEndedTab(session.id) }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .rdp:
            RDPContainer(session: session, isActive: isActive, onConnected: {
                model.sessionConnected(session.id)
            }, onReconnecting: {
                model.sessionReconnecting(session.id)
            }, onDisconnect: {
                if model.closeTabOnDisconnect { model.closeEndedTab(session.id) }
            }, onEnded: {
                model.sessionEnded(session.id)
            }, onNeedsReconnect: {
                model.reconnect(session, fromFile: session.fromFile)
            }, onReconnect: { keepWaiting, automatic in
                // From the disconnected tab: its checkbox travels with the new session. A wait
                // that ended by itself leaves the selection alone unless Settings says otherwise,
                // so a tab in the background does not jump to the front while you work in another.
                var s = session
                s.rdpReconnectWhenAvailable = keepWaiting
                model.reconnect(s, fromFile: session.fromFile,
                                select: !automatic || model.rdpReconnectBringsTabToFront)
            })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { away }
        case .vnc:
            VNCContainer(session: session, isActive: isActive, onConnected: {
                model.sessionConnected(session.id)
            }, onDisconnect: {
                if model.vncCloseTabOnDisconnect { model.closeEndedTab(session.id) }
            }, onEnded: {
                model.sessionEnded(session.id)
            })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { away }
        case .http:
            HTTPContainer(session: session)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .externalApp:
            // Only reached when the tool cannot be run: none named, or none by that name.
            unsupported(session.node.externalApp.isEmpty
                        ? t("Error.ExternalAppNone")
                        : String(format: t("Error.ExternalAppMissing"), session.node.externalApp))
        case .unsupported:
            unsupported(String(format: t("Error.NotImplemented"), session.node.protocolType))
        }
    }

    /// Over the tab while its session is out in full screen.
    @ViewBuilder private var away: some View {
        if model.fullScreenSessionIDs.contains(session.id) {
            SessionAwayView(sessionID: session.id)
        }
    }

    private func unsupported(_ msg: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: session.node.sfSymbol).font(.system(size: 36))
            Text("\(session.node.hostname):\(session.node.port)").font(.headline)
            Text(msg).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Rests on a tab for a moment and asks the model to show that tab's live preview. Only
/// attached when the preview is on in Settings, so with it off the tabs carry no hover
/// tracking at all.
struct TabHoverPreview: ViewModifier {
    static let space = "mrngWindow"
    @EnvironmentObject var model: AppModel
    let sessionID: UUID
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.background(
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .onHover { inside in
                            model.hoverTab(sessionID, inside: inside,
                                           anchor: geo.frame(in: .named(Self.space)))
                        }
                }
            )
        } else {
            content
        }
    }
}
