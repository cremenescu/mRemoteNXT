// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import MRNGCore

/// An open session backed by a tab.
struct Session: Identifiable {
    enum Kind {
        case ssh, telnet, http, externalApp, rdp, vnc, sftp, externalTool, unsupported

        /// There was nothing to open: no such tool in the app, or a protocol it does not have.
        /// The tab says which.
        var isEmpty: Bool { self == .externalApp || self == .unsupported }

        /// Whether its tab has the light that says how the session stands: it is a connection
        /// to a server, or a tool that runs. A web page is neither.
        var hasLight: Bool {
            switch self {
            case .ssh, .telnet, .sftp, .rdp, .vnc, .externalTool: return true
            case .http, .externalApp, .unsupported: return false
            }
        }
    }
    let id = UUID()
    var title: String
    let kind: Kind
    let node: MRNGNode
    let panel: String
    /// For .externalTool: its command line, macros and all. They are filled in at launch
    /// (TerminalView, with ToolCommand).
    var template: String? = nil
    /// For .externalTool: the tool the connection itself names, not one picked from its menu.
    var ownTool = false
    /// The connection's password in the file, decrypted. Empty while the connection logs on
    /// from 1Password.
    var filePassword: String = ""
    /// The RD Gateway's. Empty when the gateway takes the connection's own logon, or when
    /// there is no gateway.
    var fileGatewayPassword: String = ""
    /// Opened from an .rdp file or an rdp:// link: the node is not in the configuration,
    /// so the session is never remembered for restore and keeps the password it was given.
    var temporary = false
    /// Jump hosts to reach this one through, outermost first. Empty for a direct
    /// connection and for every protocol that does not go out over ssh.
    var hops: [Hop] = []
    /// What was read from 1Password for this session (see SessionLogons).
    var read: [LogonPart: Logon] = [:]
    var logonState: LogonState = .ready
    /// Logons that would come from 1Password, taken from the file because the user said so.
    var fromFile: Set<LogonPart> = []
    /// VNC, for this tab only (the tab's menu): the desktop fitted into the tab or at one
    /// remote pixel per point, and whether it is only watched. nil = as the connection says.
    var vncFits: Bool? = nil
    var vncViewOnly: Bool? = nil
    /// RDP, for this tab only: the "reconnect when available" checkbox as last set on the
    /// disconnected tab, so it survives the reconnect. nil = as Settings says.
    var rdpReconnectWhenAvailable: Bool? = nil
    /// RDP servers without TLS ("host:port") that were let through once, with Connect Once.
    /// Handed on when the tab connects again by itself to go on with older graphics, which is
    /// still the same connection to the person who answered.
    var rdpAllowedWithoutTLS: Set<String> = []

    enum LogonState: Equatable {
        case ready
        case reading(LogonPart)
        case failed(LogonFailure)
    }

    var username: String { read[.connection]?.username ?? node.username }
    var domain: String { read[.connection]?.domain ?? node.domain }
    var password: String { read[.connection]?.password ?? filePassword }
    /// Set when the logon is an SSH key kept in 1Password.
    var publicKey: String { read[.connection]?.publicKey ?? "" }
    var gatewayUsername: String { read[.gateway]?.username ?? node.gatewayUsername }
    var gatewayDomain: String { read[.gateway]?.domain ?? node.gatewayDomain }
    var gatewayPassword: String { read[.gateway]?.password ?? fileGatewayPassword }

    // What there is to do with it, in its tab's menu and in the bar above it.

    /// It shows a desktop, which can have a Space of its own.
    var showsDesktop: Bool { kind == .rdp || kind == .vnc }
    /// A desktop that is only watched takes no keys.
    var takesCtrlAltDel: Bool { kind == .rdp || kind == .vnc && !vncViewOnlyNow }
    var copiesPassword: Bool { !password.isEmpty || !temporary && node.usesOnePassword }

    /// What stands before and after the connection's name in the title, so the tab follows
    /// when the connection is renamed. nil when the title is not the name's (renamed by
    /// hand or by the terminal).
    var nameInTitle: NameInTitle? = nil

    struct NameInTitle {
        var prefix = ""
        var suffix = ""
        static let plain = NameInTitle()
    }

    /// One machine on the way to the target: what `ssh -J` needs in order to dial it,
    /// and the password to answer with should it ask for one.
    struct Hop {
        let user: String
        let host: String
        let port: Int
        let password: String
        /// Set when this machine is logged on to with an SSH key kept in 1Password.
        var publicKey: String = ""

        /// `ssh -J` reads hops as `[user@]host[:port]`. The port is left off when it is
        /// the default, because a chain reads better without `:22` on every link.
        var spec: String {
            // ssh takes a bare colon as the port separator, so a literal IPv6 address has
            // to be bracketed or its own colons are read as one.
            let literal = host.contains(":") ? "[\(host)]" : host
            let hostPort = port == 22 ? literal : "\(literal):\(port)"
            return user.isEmpty ? hostPort : "\(user)@\(hostPort)"
        }
    }
}

/// Where the session of a tab stands: the light on the tab's icon.
enum SessionState {
    case connecting, connected, ended

    /// In words, for the pointer and for VoiceOver. An external tool runs rather than connects.
    func label(for kind: Session.Kind) -> String {
        switch self {
        case .connecting: return t("TabLight.Connecting")
        case .connected: return t(kind == .externalTool ? "TabLight.Running" : "TabLight.Connected")
        case .ended: return t(kind == .externalTool ? "TabLight.Finished" : "TabLight.NotConnected")
        }
    }
}

/// What a double-click in the sidebar does with a connection that already has a tab, one whose
/// session has ended included.
enum DoubleClickWithTab: String, CaseIterable, Identifiable {
    case newTab
    /// What the app did before there was a choice. The default.
    case reconnectEnded
    case switchToTab
    var id: String { rawValue }
    var label: String {
        switch self {
        case .newTab: return t("Settings.DoubleClickWithTab.NewTab")
        case .reconnectEnded: return t("Settings.DoubleClickWithTab.Ended")
        case .switchToTab: return t("Settings.DoubleClickWithTab.Go")
        }
    }
}

/// External tool: a command line with macros (%Host%, %Username%, %Port%, %Password%, %Domain%, %Name%).
struct ExternalTool: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var commandLine: String
}

/// A visible row in the flattened tree (carrying its depth for indentation).
struct FlatRow: Identifiable {
    let node: MRNGNode
    let depth: Int
    var id: String { node.id }
}

enum DropPos { case above, below, into }
struct DropIndicator: Equatable { let id: String; let pos: DropPos }

/// On-disk record of the open sessions for a given file, so they can be
/// reopened on next launch. Stores only node IDs + panel — never passwords
/// (those are re-derived from the confCons file on restore).
private struct SavedSessionState: Codable {
    struct Item: Codable { let nodeID: String; let sftp: Bool; let panel: String }
    let file: String
    let items: [Item]
    let selectedNodeID: String?
    let selectedSftp: Bool
    let selectedPanel: String?
}

/// Everything about one open configuration file: the tree, the sessions on its tabs, and
/// the passphrase they are stored under. There is one per window — the AppKit-side pieces
/// that need a model without an @EnvironmentObject find it through WindowRegistry.
@MainActor
final class AppModel: ObservableObject {
    @Published var doc: ConfCons?
    @Published var loadError: String?
    @Published var fileURL: URL?
    /// The node the editor, the status bar and the one-node commands act on. Setting it
    /// the ordinary way (a click, a new node, Reveal in sidebar) leaves just that node
    /// selected; Cmd and Shift clicks go through selectInSidebar, which widens it.
    @Published var selectedNodeID: String? {
        didSet {
            guard !extendingSelection else { return }
            selectedNodeIDs = selectedNodeID.map { [$0] } ?? []
            selectionAnchorID = selectedNodeID
        }
    }
    /// Every selected row in the sidebar, selectedNodeID among them.
    @Published var selectedNodeIDs: Set<String> = []
    /// Where a Shift-click range starts: the last row clicked without Shift.
    private var selectionAnchorID: String?
    private var extendingSelection = false
    @Published var searchText: String = ""
    @Published var sessions: [Session] = [] {
        didSet {
            persistSessionState()
            SessionFullScreen.sessionsChanged(in: self)
        }
    }
    /// Sessions out of their tabs, each alone in full screen; kept by SessionFullScreen.
    @Published var fullScreenSessionIDs: Set<UUID> = []
    @Published var selectedSessionID: UUID? {
        didSet {
            // Whatever changed the tab — a click, a shortcut, a closed tab — the preview of
            // another one has no business staying up.
            if tabPreview != nil { hideTabPreview() }
            // Each panel remembers the tab it was left on, so coming back to it lands
            // there and not on whichever tab happens to be first.
            if let id = selectedSessionID, let s = sessions.first(where: { $0.id == id }) {
                lastSelectedByPanel[s.panel] = id
            }
            persistSessionState()
        }
    }
    /// The session whose tab is on the screen.
    var frontSession: Session? { sessions.first { $0.id == selectedSessionID } }
    private var lastSelectedByPanel: [String: UUID] = [:]
    @Published var selectedPanel: String? {
        didSet { persistSessionState() }
    }
    @Published var expandedIDs: Set<String> = [] {
        didSet { saveExpanded() }
    }
    @Published var dirty = false
    /// Successful saves so far. Discard in the connection editor compares it with the count
    /// at opening: a file written in between holds what is being discarded, so the document
    /// stays dirty instead of going back to clean.
    private(set) var saveCount = 0
    @Published var treeVersion = 0
    /// Node id the sidebar should scroll to; consumed (reset to nil) by the list.
    @Published var scrollTarget: String?
    @Published var pendingDelete: MRNGNode?
    /// Sorting the whole list was asked for and waits for a yes.
    @Published var asksToSort = false
    /// Tab being dragged in the session bar, the tab it is over, and which side of it.
    /// Driven by a DragGesture rather than the system drag-and-drop: mRemoteNG does the
    /// same on Windows (DockPanelSuite captures the mouse and filters WM_MOUSEMOVE /
    /// WM_LBUTTONUP; it never calls DoDragDrop). Tracking the mouse directly avoids the
    /// overlapping drop targets and the missing cancel callback that come with the OS
    /// drag machinery.
    @Published var draggingSessionID: UUID?
    @Published var tabDropTargetID: UUID?
    @Published var tabDropBefore: Bool = true
    @Published var dropIndicator: DropIndicator?
    private var dropClearWork: DispatchWorkItem?

    /// Sets the indicator and schedules auto-clear (~0.35s after the drag stops).
    func setDropIndicator(_ ind: DropIndicator) {
        if dropIndicator != ind { dropIndicator = ind }
        dropClearWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.dropIndicator = nil }
        dropClearWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    func clearDropIndicator() {
        dropClearWork?.cancel()
        dropIndicator = nil
    }

    /// Work out which tab the pointer is over and which side of it, from the measured tab
    /// frames. Only publishes when the answer actually changes, so a drag produces a few
    /// updates rather than one per mouse move.
    func updateTabDrop(pointerX: CGFloat, frames: [UUID: CGRect], dragged: UUID) {
        var target: UUID?
        var before = true
        for (id, frame) in frames where id != dragged {
            if pointerX >= frame.minX, pointerX <= frame.maxX {
                target = id
                before = pointerX < frame.midX
                break
            }
        }
        if tabDropTargetID != target { tabDropTargetID = target }
        if tabDropBefore != before { tabDropBefore = before }
    }

    /// Apply the pending reorder. Not animated: animating a ForEach reorder of
    /// different-width items makes SwiftUI cross-fade the removal against the insertion at
    /// one position, drawing both tabs on top of each other instead of sliding them.
    func commitTabDrop() {
        defer {
            draggingSessionID = nil
            tabDropTargetID = nil
        }
        guard let dragged = draggingSessionID, let target = tabDropTargetID, dragged != target,
              let from = sessions.firstIndex(where: { $0.id == dragged }),
              let targetIdx = sessions.firstIndex(where: { $0.id == target }),
              sessions[from].panel == sessions[targetIdx].panel else { return }
        let moved = sessions.remove(at: from)
        guard var insert = sessions.firstIndex(where: { $0.id == target }) else {
            sessions.insert(moved, at: min(from, sessions.count))
            return
        }
        if !tabDropBefore { insert += 1 }
        sessions.insert(moved, at: insert)
    }
    /// Deliberately NOT persisted: it is the visibility of a modal, not a preference.
    /// It used to be saved and restored, but selectedNodeID isn't, so quitting with the
    /// editor open reopened it on an empty selection — a blank sheet with no buttons and
    /// no way out.
    ///
    /// Opening it notes the node as it is. Closing it any other way than Apply and close —
    /// Discard, Escape, Cancel on the empty sheet — puts that back (`editorClosed`). Escape
    /// closes the sheet without going through the Discard button, so it is handled here.
    @Published var editorVisible: Bool = false {
        didSet {
            guard editorVisible != oldValue else { return }
            if editorVisible { editorOpened() } else { editorClosed() }
        }
    }
    /// The panel switcher and the tab strip, hidden to give the session their room.
    @Published var tabBarsHidden = false
    /// Bound to the split view, so full screen can put the sidebar away and bring it back.
    @Published var sidebarVisibility: NavigationSplitViewVisibility = .automatic
    /// What full screen put away, to restore on the way out. nil = not in full screen.
    private var beforeFullScreen: (sidebar: NavigationSplitViewVisibility, tabBarsHidden: Bool)?

    // MARK: - Application preferences

    /// These belong to the app, not to the file, so they live in a single shared object
    /// (see Preferences). They are forwarded here because every view already reaches them
    /// through the model, and because a per-window copy would have let two windows disagree
    /// about the font size. The relay below republishes the shared object's changes as our
    /// own, so all windows redraw together.
    private let prefs = Preferences.shared
    private var prefsRelay: AnyCancellable?

    var uiFontSize: Double {
        get { prefs.uiFontSize } set { prefs.uiFontSize = newValue }
    }
    var terminalFontSize: Double {
        get { prefs.terminalFontSize } set { prefs.terminalFontSize = newValue }
    }
    var terminalTheme: String {
        get { prefs.terminalTheme } set { prefs.terminalTheme = newValue }
    }
    var scrollbackLines: Int {
        get { prefs.scrollbackLines } set { prefs.scrollbackLines = newValue }
    }
    var rowHeight: Double {
        get { prefs.rowHeight } set { prefs.rowHeight = newValue }
    }
    var showProtocol: Bool {
        get { prefs.showProtocol } set { prefs.showProtocol = newValue }
    }
    var showPasswordPlain: Bool {
        get { prefs.showPasswordPlain } set { prefs.showPasswordPlain = newValue }
    }
    var cursorBlinkSpeed: CursorBlinkSpeed {
        get { prefs.cursorBlinkSpeed } set { prefs.cursorBlinkSpeed = newValue }
    }
    var optionAsMetaKey: Bool {
        get { prefs.optionAsMetaKey } set { prefs.optionAsMetaKey = newValue }
    }
    var updateTabTitleFromTerminal: Bool {
        get { prefs.updateTabTitleFromTerminal } set { prefs.updateTabTitleFromTerminal = newValue }
    }
    var closeTabOnDisconnect: Bool {
        get { prefs.closeTabOnDisconnect } set { prefs.closeTabOnDisconnect = newValue }
    }
    var vncCloseTabOnDisconnect: Bool { prefs.vncCloseTabOnDisconnect }

    /// Whether an SSH, Telnet or SFTP tab closes now that its session has ended (Settings,
    /// Close tab on exit). An External Tool's tab stays, with what the tool printed.
    func closesTab(of kind: Session.Kind, clean: Bool) -> Bool {
        guard kind == .ssh || kind == .telnet || kind == .sftp else { return false }
        switch prefs.terminalCloseOnExit {
        case .always: return true
        case .never: return false
        case .clean: return clean
        }
    }
    var tabHoverPreview: Bool { prefs.tabHoverPreview }
    var rdpReconnectBringsTabToFront: Bool { prefs.rdpReconnectBringsTabToFront }

    /// The tab whose live preview is showing, and where the tab sits in the window.
    struct TabPreview: Equatable {
        let id: UUID
        let anchor: CGRect
    }
    @Published private(set) var tabPreview: TabPreview?
    private var tabPreviewWork: DispatchWorkItem?

    /// The pointer entered or left a tab. The preview follows after a short rest, only for a
    /// tab that is not the one on screen, and never mid-drag.
    func hoverTab(_ id: UUID, inside: Bool, anchor: CGRect) {
        tabPreviewWork?.cancel()
        guard inside else {
            if tabPreview?.id == id { tabPreview = nil }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.tabHoverPreview, id != self.selectedSessionID,
                  self.draggingSessionID == nil else { return }
            self.tabPreview = TabPreview(id: id, anchor: anchor)
        }
        tabPreviewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func hideTabPreview() {
        tabPreviewWork?.cancel()
        if tabPreview != nil { tabPreview = nil }
    }
    var restoreSessions: Bool {
        get { prefs.restoreSessions } set { prefs.restoreSessions = newValue }
    }
    var autosaveMinutes: Int {
        get { prefs.autosaveMinutes } set { prefs.autosaveMinutes = newValue }
    }
    var backupKeepCount: Int {
        get { prefs.backupKeepCount } set { prefs.backupKeepCount = newValue }
    }
    var sharedFolderPath: String {
        get { prefs.sharedFolderPath } set { prefs.sharedFolderPath = newValue }
    }
    var diagnosticLogging: Bool {
        get { prefs.diagnosticLogging } set { prefs.diagnosticLogging = newValue }
    }
    var externalTools: [ExternalTool] {
        get { prefs.externalTools } set { prefs.externalTools = newValue }
    }

    /// Passphrase the file's stored passwords are encrypted with. Starts as mRemoteNG's
    /// default and is replaced once the user unlocks a file that uses a custom one.
    private(set) var masterPassword = MRNGCrypto.defaultPassword
    /// True when the open file uses a passphrase other than mRemoteNG's public default.
    var hasCustomMasterPassword: Bool { masterPassword != MRNGCrypto.defaultPassword }
    /// Set while a file is open but still locked, so the UI can ask for the passphrase.
    @Published var needsMasterPassword: URL?

    init() {
        // Take the snapshot of what was open at quit before any window rewrites the list.
        _ = LaunchState.openDocuments
        prefsRelay = prefs.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            // The interval may be what just changed; rescheduling is a no-op if it isn't.
            DispatchQueue.main.async { self?.rescheduleAutosave() }
        }
        WindowRegistry.shared.register(self)
        rescheduleAutosave()
    }

    deinit { autosaveTimer?.invalidate() }

    // MARK: - Autosave

    private var autosaveTimer: Timer?
    private var autosaveTimerMinutes = 0
    private func rescheduleAutosave() {
        let minutes = prefs.autosaveMinutes
        guard minutes != autosaveTimerMinutes else { return }
        autosaveTimerMinutes = minutes
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        guard minutes > 0 else { return }
        let t = Timer(timeInterval: TimeInterval(minutes) * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosave() }
        }
        // .common so it keeps firing while a menu is open or a window is being dragged.
        RunLoop.main.add(t, forMode: .common)
        autosaveTimer = t
    }

    private func autosave() {
        guard prefs.autosaveMinutes > 0, dirty, doc != nil, fileURL != nil else { return }
        // Never write out a file that is still locked: its passwords are encrypted with a
        // passphrase we haven't been given, and nothing here should touch it unattended.
        guard needsMasterPassword == nil else { return }
        // Nor while the connection editor is open: what it holds can still be discarded,
        // and a file written now would keep a new connection, or an edit, that Discard then
        // takes back only in memory. The first tick after it closes saves it.
        guard !editorVisible else { return }
        save()
    }

    private var started = false

    /// Load whatever this window is meant to show. `request` is a specific file, a
    /// deliberately blank window, or — when nil, which is the window macOS opens at launch —
    /// whatever was open last time. Called from the window's onAppear, which can fire more
    /// than once, so it only ever runs its first time.
    func start(request: WindowRequest?) {
        guard !started else { return }
        started = true

        let path: String?
        if let request {
            path = request.path.isEmpty ? nil : request.path
        } else {
            path = LaunchState.openDocuments.first ?? UserDefaults.standard.string(forKey: "lastOpenedFile")
        }
        guard let path, FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(fileURLWithPath: path)
        // Another window may already have it: two windows on one file would be two
        // independent copies of the tree, and the last save would win. This is the restore
        // path racing with whatever macOS reopened by itself, so the spare window goes away
        // rather than sitting there empty.
        if let existing = WindowRegistry.shared.model(withFile: url), existing !== self {
            DispatchQueue.main.async { WindowRegistry.shared.window(for: self)?.close() }
            return
        }
        load(url: url)
        restoreOpenSessions()
    }

    func zoomTerminal(_ delta: Double) {
        terminalFontSize = min(28, max(8, terminalFontSize + delta))
    }

    /// Import a Royal TS / Royal TSX document into the open configuration. The imported
    /// tree is appended at the root; nothing is written to disk until the file is saved,
    /// so a bad import can be abandoned by closing without saving.
    func importRoyalTSPanel() {
        guard doc != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = t("Import.RoyalPrompt")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let result = try RoyalTSImporter.load(fileURL: url)
            guard var d = doc else { return }
            for root in result.roots {
                root.parent = nil
                d.roots.append(root)
                expandedIDs.insert(root.id)
            }
            doc = d
            markDirty()

            let alert = NSAlert()
            alert.messageText = t("Import.DoneTitle")
            var body = String(format: t("Import.DoneBody"), result.connections, result.documentName)
            if result.passwordsNotImported > 0 {
                body += "\n\n" + String(format: t("Import.NoPasswordNote"), result.passwordsNotImported)
            }
            if !result.skipped.isEmpty {
                let list = result.skipped.sorted { $0.key < $1.key }
                    .map { "\($0.key) × \($0.value)" }.joined(separator: ", ")
                body += "\n\n" + String(format: t("Import.SkippedNote"), list)
            }
            alert.informativeText = body
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = t("Import.FailedTitle")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Import Microsoft .rdp files, as many as are picked, into the selected folder (the
    /// folder of the selected connection, or the top of the tree). Like the Royal TS import,
    /// nothing is written until the file is saved.
    func importRDPFilesPanel() {
        guard doc != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "rdp") ?? .data]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = t("Import.RDPPrompt")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let parent = targetContainer()
        var imported: [MRNGNode] = []
        var failed: [String] = []
        var hadPasswords = false
        let urls = panel.urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for url in urls {
            guard let data = try? Data(contentsOf: url) else {
                failed.append(String(format: t("Import.RDPUnreadable"), url.lastPathComponent))
                continue
            }
            let settings = RDPFile.parse(data: data)
            guard let node = RDPFile.makeConnection(name: url.deletingPathExtension().lastPathComponent,
                                                    settings: settings) else {
                failed.append(String(format: t("Import.RDPNoAddress"), url.lastPathComponent))
                continue
            }
            hadPasswords = hadPasswords || RDPFile.hadPassword(settings)
            imported.append(node)
        }
        for node in imported {
            if let parent { parent.addChild(node) } else { doc?.roots.append(node) }
        }
        if !imported.isEmpty {
            if let parent { expandedIDs.insert(parent.id) }
            if let last = imported.last { revealInSidebar(last) }
            markDirty()
        }

        let alert = NSAlert()
        alert.alertStyle = imported.isEmpty ? .warning : .informational
        alert.messageText = t("Import.RDPDoneTitle")
        var body = parent.map { String(format: t("Import.RDPDoneBodyFolder"), imported.count, urls.count, $0.name) }
            ?? String(format: t("Import.RDPDoneBodyRoot"), imported.count, urls.count)
        if hadPasswords { body += "\n\n" + t("Import.RDPPasswordNote") }
        if !failed.isEmpty { body += "\n\n" + t("Import.RDPFailedNote") + "\n" + failed.joined(separator: "\n") }
        alert.informativeText = body
        alert.runModal()
    }

    func openFilePanel() {
        WindowRouter.shared.openFilePanel(preferring: self)
    }

    /// Create a new, empty confCons.xml at a user-chosen location and open it.
    func newDocumentPanel() {
        WindowRouter.shared.newDocumentPanel(preferring: self)
    }

    /// Build an empty ConfCons (mRemoteNG 2.6, default passphrase) and write it to disk.
    /// Returns nil on success, or a message describing why it failed.
    static func writeEmptyDocument(to url: URL) -> String? {
        let iterations = 1000
        guard let protectedEnc = MRNGCrypto.encrypt(
            plaintext: "ThisIsNotProtected",
            password: MRNGCrypto.defaultPassword,
            iterations: iterations) else {
            return String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
        }
        let blank = ConfCons(
            encryptionEngine: "AES",
            blockCipherMode: "GCM",
            kdfIterations: iterations,
            fullFileEncryption: false,
            protected: protectedEnc,
            confVersion: "2.6",
            roots: []
        )
        do {
            guard let xml = ConfConsSerializer.serialize(blank) else {
                return String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
            }
            try xml.write(to: url, atomically: true, encoding: String.Encoding.utf8)
            return nil
        } catch {
            return String(format: t("Error.SaveFailed"), error.localizedDescription)
        }
    }

    /// Close the current document and return to the empty state.
    /// Disconnects all sessions; the next launch will not auto-reopen anything.
    func closeDocument() {
        let closing = fileURL
        // Stop all open sessions (RDP threads, terminal subprocesses, etc.).
        for s in sessions { closeSession(s.id) }
        sessions.removeAll()
        selectedSessionID = nil
        selectedPanel = nil
        doc = nil
        fileURL = nil
        loadError = nil
        selectedNodeID = nil
        searchText = ""
        expandedIDs.removeAll()
        editorVisible = false
        pendingDelete = nil
        dirty = false
        if UserDefaults.standard.string(forKey: "lastOpenedFile") == closing?.path {
            UserDefaults.standard.removeObject(forKey: "lastOpenedFile")
        }
        WindowRegistry.shared.syncOpenDocuments()
    }

    /// A file encrypted as a whole whose password is not known yet: there is no tree to show
    /// until it is unlocked, only what is needed to check a candidate password.
    private var lockedFile: (url: URL, check: PasswordCheck)?

    func load(url: URL, password: String? = nil) {
        do {
            let parsed: ConfCons
            do {
                parsed = try ConfConsParser.parse(fileURL: url, password: password ?? MRNGCrypto.defaultPassword)
            } catch ConfConsError.passwordRequired(let check) {
                // The whole file is under a master password of its own: the one remembered
                // for it, if it fits, otherwise ask — the tree itself is behind it this time.
                if password == nil, let saved = MasterPasswordStore.password(for: url), check.accepts(saved) {
                    load(url: url, password: saved)
                    return
                }
                self.doc = nil
                self.fileURL = url
                self.lockedFile = (url, check)
                self.loadError = t("Error.FileLocked")
                self.needsMasterPassword = url
                return
            }
            self.lockedFile = nil
            self.fileURL = url
            self.doc = parsed
            self.loadError = nil
            // Ids rewritten on load have to reach the disk, or the next launch repairs the
            // same file again with different ids and nothing remembered about those nodes
            // (open sessions, jump hosts) survives a restart.
            if parsed.repairedDuplicateIDs > 0 { markDirty() }
            UserDefaults.standard.set(url.path, forKey: "lastOpenedFile")
            WindowRegistry.shared.syncOpenDocuments()
            loadExpanded(for: parsed)
            // Work out the passphrase: the public default, one already in the keychain for
            // this file, or ask. An empty Protected attribute means nothing to check against.
            self.masterPassword = password ?? MRNGCrypto.defaultPassword
            self.needsMasterPassword = nil
            if password == nil, !parsed.protected.isEmpty,
               !parsed.acceptsMasterPassword(MRNGCrypto.defaultPassword) {
                if let saved = MasterPasswordStore.password(for: url), parsed.acceptsMasterPassword(saved) {
                    self.masterPassword = saved
                } else {
                    self.needsMasterPassword = url
                }
            }
            if needsMasterPassword == nil { upgradeIfLegacy() }
        } catch ConfConsError.kdfIterationsOutOfRange(let count) {
            self.doc = nil
            self.loadError = String(format: t("Error.KdfIterationsOutOfRange"), count)
        } catch {
            self.doc = nil
            self.loadError = String(format: t("Error.ParseFailed"), "\(error)")
        }
    }

    func node(byID id: String?) -> MRNGNode? {
        guard let id, let doc else { return nil }
        return doc.allNodes().first { $0.id == id }
    }

    /// The jump hosts standing between this Mac and `node`, outermost first.
    func hopNodes(for node: MRNGNode) -> [MRNGNode] {
        // Jump hosts are an ssh idea, and `-J` is the only place they are spent. Gating it
        // here rather than at each call site keeps a connection of another protocol that
        // somehow carries the attribute from resolving hops it cannot use.
        guard node.protocolType == "SSH1" || node.protocolType == "SSH2" else { return [] }
        return node.jumpChain(resolve: { self.node(byID: $0) })
    }

    func decryptedPassword(for node: MRNGNode) -> String {
        decrypt(node.encryptedPassword)
    }

    func decryptedGatewayPassword(for node: MRNGNode) -> String {
        decrypt(node.gatewayEncryptedPassword)
    }

    /// A stored secret in plain text; empty when there is none or it doesn't decrypt.
    func decrypt(_ enc: String) -> String {
        guard !enc.isEmpty, let doc else { return "" }
        return MRNGCrypto.decrypt(base64: enc, password: masterPassword, iterations: doc.kdfIterations) ?? ""
    }

    /// Try to unlock the open file with `candidate`. Returns false if it doesn't decrypt
    /// the Protected blob, leaving the file locked.
    @discardableResult
    func unlock(with candidate: String, remember: Bool) -> Bool {
        if doc == nil, let locked = lockedFile {
            guard locked.check.accepts(candidate) else { return false }
            if remember { MasterPasswordStore.save(candidate, for: locked.url) }
            load(url: locked.url, password: candidate)
            guard doc != nil else { return false }
            restoreOpenSessions()
            return true
        }
        guard let doc, !doc.protected.isEmpty else { return false }
        guard doc.acceptsMasterPassword(candidate) else { return false }
        masterPassword = candidate
        needsMasterPassword = nil
        if remember, let url = fileURL { MasterPasswordStore.save(candidate, for: url) }
        upgradeIfLegacy()
        treeVersion &+= 1
        return true
    }

    /// A file saved by mRemoteNG 1.75 or older keeps its passwords in the old scheme, which
    /// nothing here writes. Once its master password is known they are sealed again in the
    /// current one, in memory only: the file on disk changes when it is next saved, as it
    /// does with mRemoteNG, and the backup made before that save keeps the old one.
    private func upgradeIfLegacy() {
        guard var upgraded = doc, upgraded.usesLegacyEncryption else { return }
        // Nil only if sealing failed, which fixed-size keys and nonces leave no way for; nothing
        // was changed then, and the passwords stay unreadable as they were before this.
        guard let unreadable = upgraded.upgradeLegacyEncryption(password: masterPassword) else { return }
        doc = upgraded
        treeVersion &+= 1
        guard !unreadable.isEmpty else { return }
        let body = String(format: t("Legacy.Unreadable"), unreadable.count)
            + "\n\n" + Self.names(of: unreadable.map(\.node))
        // After the load has finished: this can run while the window is still coming up.
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = t("Legacy.UnreadableTitle")
            alert.informativeText = body
            alert.runModal()
        }
    }

    /// The connections named in a message, each once, the first few of them.
    private static func names(of nodes: [MRNGNode]) -> String {
        var seen = Set<String>()
        let unique = nodes.filter { seen.insert($0.id).inserted }.map(\.name)
        let shown = unique.prefix(10).joined(separator: ", ")
        return unique.count > 10 ? shown + ", …" : shown
    }

    /// Change the file's master password: every stored password is decrypted with the old
    /// passphrase and re-encrypted with the new one, and the root Protected blob is rebuilt
    /// with the marker mRemoteNG expects. Nothing is written to disk until the file is
    /// saved, so a mistake can still be abandoned by closing without saving.
    ///
    /// Passing mRemoteNG's default passphrase removes the protection.
    ///
    /// All or nothing. It used to skip nodes that would not decrypt with the old passphrase
    /// and carry on, which left those passwords sealed under a key the file no longer
    /// admitted to using — unrecoverable after the next save, and silent about it. Now the
    /// whole document is converted in memory first, and a single failure abandons the change
    /// with the file untouched.
    ///
    /// Returns true when the passphrase was changed.
    @discardableResult
    func changeMasterPassword(to newPassword: String) -> Bool {
        guard var doc else { return false }
        let old = masterPassword
        guard old != newPassword else { return false }

        // Every secret the file keeps, not only the connection passwords: a gateway password
        // left behind stayed sealed under the old passphrase and could no longer be read.
        let iterations = doc.kdfIterations
        guard let plan = doc.resealSecrets(
                open: { MRNGCrypto.decrypt(base64: $0, password: old, iterations: iterations) },
                newPassword: newPassword, iterations: iterations) else {
            reportMasterPasswordFailure(t("Master.FailedEncrypt"))
            return false
        }
        guard plan.unreadable.isEmpty else {
            reportMasterPasswordFailure(String(format: t("Master.FailedUnreadable"), plan.unreadable.count)
                                        + "\n\n" + Self.names(of: plan.unreadable.map(\.node)))
            return false
        }
        guard let protectedBlob = MRNGCrypto.makeProtected(password: newPassword,
                                                           iterations: iterations) else {
            reportMasterPasswordFailure(t("Master.FailedEncrypt"))
            return false
        }

        plan.apply()
        doc.protected = protectedBlob
        self.doc = doc
        masterPassword = newPassword
        if let url = fileURL {
            if newPassword == MRNGCrypto.defaultPassword {
                MasterPasswordStore.clear(for: url)
            } else {
                MasterPasswordStore.save(newPassword, for: url)
            }
        }
        markDirty()
        return true
    }

    private func reportMasterPasswordFailure(_ body: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("Master.FailedTitle")
        alert.informativeText = body
        alert.runModal()
    }

    /// Nil when there is nothing to encrypt or the encryption failed — never an empty
    /// string, which a caller would happily write over a perfectly good password.
    func encrypt(_ plaintext: String) -> String? {
        guard let doc, !plaintext.isEmpty else { return nil }
        return MRNGCrypto.encrypt(plaintext: plaintext, password: masterPassword, iterations: doc.kdfIterations)
    }

    // MARK: - Editing / saving

    func markDirty() { dirty = true; treeVersion &+= 1; retitleRenamedConnections() }

    /// A tab named after its connection follows a rename as you type, as the sidebar row does.
    private func retitleRenamedConnections() {
        for i in sessions.indices {
            guard let around = sessions[i].nameInTitle else { continue }
            let title = around.prefix + sessions[i].node.name + around.suffix
            if sessions[i].title != title { sessions[i].title = title }
        }
    }

    /// Reveal a node in the sidebar: expand every ancestor so the row exists, select it,
    /// and ask the list to scroll to it. The search filter is cleared first — an active
    /// filter can exclude the target from visibleRows(), and then the jump would silently
    /// do nothing.
    func revealInSidebar(_ node: MRNGNode) {
        if !searchText.isEmpty { searchText = "" }
        var ancestor = node.parent
        while let cur = ancestor {
            expandedIDs.insert(cur.id)
            ancestor = cur.parent
        }
        selectedNodeID = node.id
        scrollTarget = node.id
    }

    /// Container into which new nodes are inserted, derived from the current selection.
    private func targetContainer() -> MRNGNode? {
        if let sel = node(byID: selectedNodeID) {
            return sel.isContainer ? sel : sel.parent
        }
        return nil
    }

    /// The types offered for a new connection: the ones that open. The editor's own list is
    /// longer, for files that already have the others.
    static let newConnectionTypes = ["RDP", "VNC", "SSH2", "Telnet", "HTTP", "HTTPS", "IntApp"]

    /// A connection or folder just created and what was there before it, for as long as it
    /// only exists because of its editor.
    private typealias NewNode = (id: String, dirtyBefore: Bool, savesBefore: Int, selectedBefore: String?)
    /// The new node the editor is open on.
    private var newNode: NewNode?
    /// A new node whose editor was closed without Apply: taken away once the sheet is gone.
    private var discardedNode: NewNode?
    /// The node the editor opened on, as it was then.
    private var editorOpening: (id: String, attributes: [String: String], dirtyBefore: Bool, savesBefore: Int)?
    /// Apply and close is what is closing the editor.
    private var editorApplied = false

    /// Adds a connection to the selected folder and opens its editor.
    func addConnection(type: String = "RDP") {
        addNew(MRNGNode.makeConnection(name: t("Connection.NewConnectionName"), protocolType: type))
    }

    /// Adds a folder to the selected folder and opens its editor, as for a connection: closed
    /// without Apply, it is not made after all.
    func addFolder() {
        addNew(MRNGNode.makeContainer(name: t("Connection.NewFolderName")))
    }

    private func addNew(_ node: MRNGNode) {
        // With no file open there is nothing to add to, and the editor would come up empty.
        guard doc != nil else { return }
        // One discarded a moment ago whose sheet is still on its way out.
        takeAwayDiscarded()
        let before = (dirty, saveCount, selectedNodeID)
        insertNew(node)
        newNode = (node.id, before.0, before.1, before.2)
        editorVisible = true
    }

    /// Apply and close in the editor: what it changed stays, a new node too.
    func applyEditor() {
        editorApplied = true
        editorVisible = false
    }

    private func editorOpened() {
        editorApplied = false
        editorOpening = node(byID: selectedNodeID).map { ($0.id, $0.attributes, dirty, saveCount) }
    }

    /// Any way out but Apply and close puts back what the editor changed. A new node goes
    /// away altogether, once the sheet is gone (`editorDismissed`).
    private func editorClosed() {
        let opening = editorOpening, applied = editorApplied
        editorOpening = nil
        editorApplied = false
        if let new = newNode {
            newNode = nil
            if !applied { discardedNode = new }
            return
        }
        guard !applied, let opening, let node = node(byID: opening.id),
              node.attributes != opening.attributes else { return }
        node.attributes = opening.attributes
        // The sidebar and the open tabs follow the name as it is typed, so they follow it back.
        markDirty()
        // Clean again only if it was clean at opening and nothing was written since: a save
        // in between put the edits being discarded into the file.
        dirty = opening.dirtyBefore || saveCount != opening.savesBefore
    }

    /// Once the editor is off the screen, not while it is closing: it shows the selected
    /// node, and removing that under it would leave it showing another one on the way out.
    func editorDismissed() {
        takeAwayDiscarded()
    }

    private func takeAwayDiscarded() {
        guard let gone = discardedNode else { return }
        discardedNode = nil
        guard let node = node(byID: gone.id) else { return }
        deleteNode(node)
        // Clean again only if nothing was written while it existed: otherwise the file
        // still has it, and only another save takes it out.
        dirty = gone.dirtyBefore || saveCount != gone.savesBefore
        selectedNodeID = gone.selectedBefore
    }

    func duplicateNode(_ node: MRNGNode) {
        let copied = node.deepCopy(name: duplicateName(for: node))
        if let parent = node.parent {
            let idx = parent.children.firstIndex { $0 === node } ?? parent.children.count - 1
            parent.addChild(copied, at: idx + 1)
            expandedIDs.insert(parent.id)
        } else {
            let idx = doc?.roots.firstIndex { $0 === node } ?? ((doc?.roots.count ?? 1) - 1)
            doc?.roots.insert(copied, at: min(idx + 1, doc?.roots.count ?? 0))
            copied.parent = nil
        }
        if copied.isContainer {
            expandedIDs.insert(copied.id)
        }
        selectedNodeID = copied.id
        markDirty()
    }

    // MARK: - Selecting several rows

    /// A click on a sidebar row. Plain selects that row alone; Cmd adds it to the selection
    /// or takes it out; Shift selects every visible row from the anchor to this one.
    func selectInSidebar(_ node: MRNGNode, toggle: Bool, range: Bool) {
        if range, let anchor = selectionAnchorID {
            let ids = visibleRows().map(\.node.id)
            guard let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: node.id) else {
                selectedNodeID = node.id
                return
            }
            extendingSelection = true
            selectedNodeID = node.id
            selectedNodeIDs = Set(ids[min(a, b)...max(a, b)])
            extendingSelection = false
        } else if toggle {
            var ids = selectedNodeIDs
            extendingSelection = true
            if ids.contains(node.id) {
                ids.remove(node.id)
                // The node the editor shows has to be one that is still selected.
                if selectedNodeID == node.id {
                    selectedNodeID = visibleRows().first { ids.contains($0.node.id) }?.node.id
                }
            } else {
                ids.insert(node.id)
                selectedNodeID = node.id
            }
            selectedNodeIDs = ids
            selectionAnchorID = node.id
            extendingSelection = false
        } else {
            selectedNodeID = node.id
        }
    }

    /// True when the row belongs to a selection of more than one row, which is when its
    /// menu and its drag act on the whole selection rather than on the row alone.
    func isInMultipleSelection(_ node: MRNGNode) -> Bool {
        selectedNodeIDs.count > 1 && selectedNodeIDs.contains(node.id)
    }

    /// The selected nodes in the order the sidebar shows them, leaving out rows hidden by a
    /// collapsed folder or the search filter, and any node inside another selected folder:
    /// that folder takes it along already.
    func selectedNodesInOrder() -> [MRNGNode] {
        let picked = visibleRows().map(\.node).filter { selectedNodeIDs.contains($0.id) }
        return picked.filter { node in !picked.contains { node.isDescendant(of: $0) } }
    }

    /// What a drag from this row carries: the whole selection when the row is part of it,
    /// otherwise the row alone.
    func dragNodes(from node: MRNGNode) -> [MRNGNode] {
        isInMultipleSelection(node) ? selectedNodesInOrder() : [node]
    }

    /// Select exactly these nodes, the first one being the one the editor shows.
    private func select(_ nodes: [MRNGNode]) {
        guard let first = nodes.first else { selectedNodeID = nil; return }
        extendingSelection = true
        selectedNodeID = first.id
        selectedNodeIDs = Set(nodes.map(\.id))
        selectionAnchorID = first.id
        extendingSelection = false
    }

    /// Put the nodes into a new folder, made where the first of them sits.
    func newFolder(containing nodes: [MRNGNode]) {
        guard let first = nodes.first else { return }
        let folder = MRNGNode.makeContainer(name: t("Connection.NewFolderName"))
        if let parent = first.parent {
            parent.addChild(folder, at: parent.children.firstIndex { $0 === first })
        } else {
            let index = doc?.roots.firstIndex { $0 === first } ?? (doc?.roots.count ?? 0)
            folder.parent = nil
            doc?.roots.insert(folder, at: index)
        }
        for node in nodes { moveNode(node, into: folder, at: nil) }
        expandedIDs.insert(folder.id)
        selectedNodeID = folder.id
        markDirty()
    }

    // MARK: - Move to / Copy to a folder

    /// Folders the nodes may be sent to: every container in the tree except the nodes
    /// themselves and anything beneath them, since a folder cannot become its own ancestor.
    func destinationFolders(excluding nodes: [MRNGNode]) -> [MRNGNode] {
        (doc?.roots ?? []).filter { isDestination($0, for: nodes) }
    }

    /// Child folders of a folder, filtered the same way.
    func destinationFolders(under parent: MRNGNode, excluding nodes: [MRNGNode]) -> [MRNGNode] {
        parent.children.filter { isDestination($0, for: nodes) }
    }

    private func isDestination(_ folder: MRNGNode, for nodes: [MRNGNode]) -> Bool {
        folder.isContainer && !nodes.contains { folder === $0 || folder.isDescendant(of: $0) }
    }

    /// Move a node to the end of a folder, or to the end of the root when folder is nil.
    func move(_ node: MRNGNode, toFolder folder: MRNGNode?) {
        guard folder !== node.parent else { return }
        _ = moveNode(node, into: folder, at: nil)
        selectedNodeID = node.id
    }

    /// Move several nodes to the end of a folder, in the order given, and keep them selected.
    func move(_ nodes: [MRNGNode], toFolder folder: MRNGNode?) {
        guard nodes.count > 1 else {
            if let node = nodes.first { move(node, toFolder: folder) }
            return
        }
        for node in nodes where node.parent !== folder { moveNode(node, into: folder, at: nil) }
        select(nodes)
    }

    /// Copy several nodes into a folder and select the copies.
    func copy(_ nodes: [MRNGNode], toFolder folder: MRNGNode?) {
        let copies = nodes.map { copy($0, toFolder: folder) }
        if copies.count > 1 { select(copies) }
    }

    /// Copy a node into a folder. The copy keeps its name — a different folder has no
    /// clash to resolve — and only takes a suffix when the destination already holds one
    /// by that name, which is what copying into the node's own folder amounts to.
    @discardableResult
    func copy(_ node: MRNGNode, toFolder folder: MRNGNode?) -> MRNGNode {
        let siblings = folder.map { $0.children } ?? (doc?.roots ?? [])
        let taken = Set(siblings.map(\.name))
        var name = node.name
        if taken.contains(name) {
            name = String(format: t("Connection.CopyNameFormat"), node.name)
            var n = 2
            while taken.contains(name) {
                name = String(format: t("Connection.CopyNameNumberedFormat"), node.name, n)
                n += 1
            }
        }
        let copied = node.deepCopy(name: name)
        if let folder {
            folder.addChild(copied)
            expandedIDs.insert(folder.id)
        } else {
            copied.parent = nil
            doc?.roots.append(copied)
        }
        if copied.isContainer { expandedIDs.insert(copied.id) }
        selectedNodeID = copied.id
        markDirty()
        return copied
    }

    private func duplicateName(for node: MRNGNode) -> String {
        let base = String(format: t("Connection.CopyNameFormat"), node.name)
        let siblingNames: Set<String>
        if let parent = node.parent {
            siblingNames = Set(parent.children.map(\.name))
        } else {
            siblingNames = Set(doc?.roots.map(\.name) ?? [])
        }
        guard siblingNames.contains(base) else { return base }
        var index = 2
        while true {
            let candidate = String(format: t("Connection.CopyNameNumberedFormat"), node.name, index)
            if !siblingNames.contains(candidate) { return candidate }
            index += 1
        }
    }

    private func insertNew(_ node: MRNGNode) {
        if let parent = targetContainer() {
            parent.addChild(node)
            expandedIDs.insert(parent.id)
        } else {
            doc?.roots.append(node) // new root node
        }
        selectedNodeID = node.id
        markDirty()
    }

    func deleteNode(_ node: MRNGNode) {
        // Close any open sessions on this node or any of its descendants.
        let ids = Set([node] + descendants(of: node))
        sessions.filter { ids.contains($0.node) }.forEach { closeSession($0.id) }
        if node.parent != nil {
            node.removeFromParent()
        } else {
            doc?.roots.removeAll { $0 === node }
        }
        if selectedNodeID == node.id { selectedNodeID = nil }
        markDirty()
    }

    private func descendants(of node: MRNGNode) -> [MRNGNode] {
        var out: [MRNGNode] = []
        func walk(_ n: MRNGNode) { n.children.forEach { out.append($0); walk($0) } }
        walk(node)
        return out
    }

    /// Move `node` to `newParent` (or root, if nil) at the given index.
    /// Rejects moving into one of its own descendants.
    @discardableResult
    func moveNode(_ node: MRNGNode, into newParent: MRNGNode?, at index: Int?) -> Bool {
        if let newParent {
            guard newParent !== node, !newParent.isDescendant(of: node), newParent.isContainer else { return false }
            // A node sitting at the top level is in doc.roots and has no parent, so
            // addChild's own detach step finds nothing to detach and the node ends up in
            // both places at once — listed at the root and inside the folder.
            if node.parent == nil { doc?.roots.removeAll { $0 === node } }
            newParent.addChild(node, at: index)
            expandedIDs.insert(newParent.id)
        } else {
            node.removeFromParent()
            if let index, index >= 0, index <= (doc?.roots.count ?? 0) { doc?.roots.insert(node, at: index) }
            else { doc?.roots.append(node) }
        }
        markDirty()
        return true
    }

    /// Apply a move based on the drop indicator position. The ids come in sidebar order;
    /// several of them land together, in that order.
    func performMove(draggedIDs: [String], target: MRNGNode, pos: DropPos) {
        dropIndicator = nil
        let all = doc?.allNodes() ?? []
        let dragged = draggedIDs.compactMap { id in all.first { $0.id == id } }
        guard !dragged.isEmpty else { return }
        // Dropping a node on itself, or a folder into itself, is not a move.
        guard !dragged.contains(where: { $0 === target || target.isDescendant(of: $0) }) else { return }
        switch pos {
        case .into:
            guard target.isContainer else { return }
            for node in dragged { moveNode(node, into: target, at: nil) }
        case .above:
            for node in dragged { moveNode(node, relativeTo: target, after: false) }
        case .below:
            // Each one goes right below the target, so the last one goes in first.
            for node in dragged.reversed() { moveNode(node, relativeTo: target, after: true) }
        }
    }

    /// Insert `node` next to `ref` (above/below), inside ref's parent (or roots).
    func moveNode(_ node: MRNGNode, relativeTo ref: MRNGNode, after: Bool) {
        guard node !== ref else { return }
        let newParent = ref.parent
        if let newParent, newParent === node || newParent.isDescendant(of: node) { return }
        // Detach the node from its current location (parent or roots).
        node.removeFromParent()
        doc?.roots.removeAll { $0 === node }
        // Recompute ref's index after removal.
        if let newParent {
            let idx = newParent.children.firstIndex { $0 === ref } ?? newParent.children.count
            let insertAt = after ? idx + 1 : idx
            newParent.children.insert(node, at: min(insertAt, newParent.children.count))
            node.parent = newParent
        } else {
            let roots = doc?.roots ?? []
            let idx = roots.firstIndex { $0 === ref } ?? roots.count
            let insertAt = after ? idx + 1 : idx
            doc?.roots.insert(node, at: min(insertAt, doc?.roots.count ?? 0))
            node.parent = nil
        }
        markDirty()
    }

    /// Recursive alphabetical sort (flat): at every level everything sorts A-Z by name,
    /// folders and connections mixed together.
    func sortAlphabetical() {
        guard var d = doc else { return }
        func cmp(_ a: MRNGNode, _ b: MRNGNode) -> Bool {
            // caseInsensitiveCompare = ordinal (no locale) -> matches Windows sort order.
            a.name.caseInsensitiveCompare(b.name) == .orderedAscending
        }
        func sortNode(_ n: MRNGNode) {
            for c in n.children where c.isContainer { sortNode(c) }
            n.children.sort(by: cmp)
        }
        d.roots.forEach(sortNode)
        d.roots.sort(by: cmp)
        doc = d
        markDirty()
    }

    func save() {
        guard let doc, let url = fileURL else { return }
        guard let xml = ConfConsSerializer.serialize(doc, password: masterPassword) else {
            loadError = String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
            return
        }
        backUp(url)
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
            dirty = false
            saveCount &+= 1
        } catch {
            loadError = String(format: t("Error.SaveFailed"), error.localizedDescription)
        }
    }

    /// Copy the file aside before overwriting it, then drop the oldest copies beyond the
    /// configured count. Same shape as mRemoteNG (FileBackupCreator + FileBackupPruner): one
    /// copy per save, newest N kept, count 0 turns the feature off. The settings file is
    /// backed up by the same code (FileBackups), so the two rotate alike in a shared folder.
    private func backUp(_ url: URL) {
        FileBackups.backUp(url, keep: prefs.backupKeepCount)
    }

    /// The file was moved to `url` (Settings › Saving › Connection files). What the app keeps
    /// under its path goes with it: the master password remembered in the Keychain, the open
    /// folders of the tree, the sessions to reopen and its place in the list at launch. The
    /// copies made so far stay in the backups folder of the old place; the next save makes
    /// one beside the new.
    func fileMoved(to url: URL) {
        guard let old = fileURL else { return }
        let defaults = UserDefaults.standard
        MasterPasswordStore.move(from: old, to: url)
        // What a file replaced at the new path left under it goes first.
        let oldExpanded = AppModel.expandedKey(for: old.path)
        let newExpanded = AppModel.expandedKey(for: url.path)
        defaults.removeObject(forKey: newExpanded)
        if let ids = defaults.array(forKey: oldExpanded) { defaults.set(ids, forKey: newExpanded) }
        defaults.removeObject(forKey: oldExpanded)
        // The saved state names its file too, and is only reopened for that one.
        let oldSessions = AppModel.sessionsKey(for: old.path)
        let newSessions = AppModel.sessionsKey(for: url.path)
        defaults.removeObject(forKey: newSessions)
        if let data = defaults.data(forKey: oldSessions),
           let state = try? JSONDecoder().decode(SavedSessionState.self, from: data),
           let moved = try? JSONEncoder().encode(SavedSessionState(
               file: url.path, items: state.items, selectedNodeID: state.selectedNodeID,
               selectedSftp: state.selectedSftp, selectedPanel: state.selectedPanel)) {
            defaults.set(moved, forKey: newSessions)
        }
        defaults.removeObject(forKey: oldSessions)
        if defaults.string(forKey: "lastOpenedFile") == old.path {
            defaults.set(url.path, forKey: "lastOpenedFile")
        }
        fileURL = url
        // A file still locked is unlocked from where it is now.
        if let locked = lockedFile { lockedFile = (url, locked.check) }
        if needsMasterPassword != nil { needsMasterPassword = url }
        WindowRegistry.shared.syncOpenDocuments()
    }

    func kind(for node: MRNGNode) -> Session.Kind {
        switch node.protocolType {
        case "SSH1", "SSH2": return .ssh
        case "Telnet": return .telnet
        case "HTTP", "HTTPS": return .http
        case "RDP": return .rdp
        case "VNC": return .vnc
        case "IntApp": return .externalApp
        default: return .unsupported
        }
    }

    /// Where the session of each open tab stands. One closed by the server, that failed to
    /// connect or whose process is gone has ended; its tab stays, and can be reconnected in
    /// place. A tab without a light is only in here once it has ended: a web page whose logon
    /// could not be read from 1Password, or a tab that had nothing to open.
    @Published private(set) var sessionStates: [UUID: SessionState] = [:]
    /// Reads from 1Password under way, by session (see SessionLogons).
    var logonTasks: [UUID: Task<Void, Never>] = [:]

    func sessionConnected(_ id: UUID) {
        if sessionStates[id] == .connecting { sessionStates[id] = .connected }
    }

    /// The connection dropped and is being made again by itself (RDP).
    func sessionReconnecting(_ id: UUID) {
        if sessionStates[id] == .connected { sessionStates[id] = .connecting }
    }

    /// For good: reconnecting the tab makes a new session.
    func sessionEnded(_ id: UUID) {
        // A tab that was closed has nothing left to say, though its process still reports its end.
        if sessions.contains(where: { $0.id == id }) { sessionStates[id] = .ended }
        // Back in its tab, with the reason it ended on it and Reconnect in the tab's menu.
        SessionFullScreen.leave(id)
    }

    /// The tabs `node` is open in, as opening it again sees them: the first with a live session
    /// and the first whose session has ended, in the order of the tab bar. A file transfer or
    /// a tool picked from the connection's menu is not one of them.
    func tabs(of node: MRNGNode) -> (live: Session?, ended: Session?) {
        let wanted = kind(for: node)
        let mine = sessions.filter {
            $0.node === node && !$0.temporary
                && ($0.kind == wanted || $0.kind.isEmpty || wanted == .externalApp && $0.ownTool)
        }
        return (mine.first { sessionStates[$0.id] != .ended }, mine.first { sessionStates[$0.id] == .ended })
    }

    /// What `node` opens as, with what Settings has now. mRemoteNG's "external application"
    /// (IntApp) runs the External Tool the connection names, with the connection's macros. On
    /// Windows it may be docked into the tab; here it runs in a terminal tab, like every
    /// external tool.
    func opening(_ node: MRNGNode) -> (kind: Session.Kind, template: String?) {
        let kind = kind(for: node)
        guard kind == .externalApp, let tool = externalTool(named: node.externalApp) else { return (kind, nil) }
        return (.externalTool, tool.commandLine)
    }

    /// `newTab`: always open another session, as the tab menu's Duplicate does. Otherwise, for
    /// a connection that already has a tab, what Settings says a double-click does.
    func connect(_ node: MRNGNode, newTab: Bool = false) {
        guard !node.isContainer else { return }
        if !newTab, prefs.doubleClickWithTab != .newTab {
            let tabs = tabs(of: node)
            if prefs.doubleClickWithTab == .switchToTab, let live = tabs.live {
                showSession(live.id)
                return
            }
            if let ended = tabs.ended {
                reconnect(ended)
                return
            }
        }
        let now = opening(node)
        var session = Session(title: node.name, kind: now.kind, node: node,
                              panel: node.panel.isEmpty ? "General" : node.panel)
        session.template = now.template
        session.ownTool = now.kind == .externalTool
        open(session, nameInTitle: .plain)
    }

    /// How a session stands as it starts.
    private func firstState(of kind: Session.Kind) -> SessionState? {
        kind.isEmpty ? .ended : kind.hasLight ? .connecting : nil
    }

    /// Adds the tab and brings it forward.
    private func open(_ session: Session, nameInTitle: Session.NameInTitle?) {
        var session = session
        session.nameInTitle = nameInTitle
        prepare(&session)
        sessionStates[session.id] = firstState(of: session.kind)
        sessions.append(session)
        bringForward(session)
        startReading(session)
        if opensInFullScreen(session) { SessionFullScreen.request(session.id, model: self) }
    }

    /// Distinct panels (in first-seen order) among the currently open sessions.
    func panels() -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for s in sessions where !seen.contains(s.panel) { seen.insert(s.panel); out.append(s.panel) }
        return out
    }

    func sessions(inPanel panel: String?) -> [Session] {
        sessions.filter { $0.panel == panel }
    }

    // MARK: - Full screen

    /// Full screen is for the session: the sidebar and the tab bars go, and come back as
    /// they were on the way out. Either can still be brought back while in full screen.
    func willEnterFullScreen() {
        guard beforeFullScreen == nil else { return }
        beforeFullScreen = (sidebarVisibility, tabBarsHidden)
        sidebarVisibility = .detailOnly
        tabBarsHidden = true
    }

    func willExitFullScreen() {
        guard let saved = beforeFullScreen else { return }
        beforeFullScreen = nil
        sidebarVisibility = saved.sidebar
        tabBarsHidden = saved.tabBarsHidden
    }

    /// The tab menu's Full screen: one session alone in a Space of its own, or back in its
    /// tab. The window's own full screen above takes every tab along; this takes one.
    func setFullScreen(_ session: Session, _ on: Bool) {
        if on {
            SessionFullScreen.request(session.id, model: self)
        } else {
            SessionFullScreen.leave(session.id)
        }
    }

    /// A connection set to Full screen (mRemoteNG's Fullscreen resolution, or screen mode 2
    /// in an .rdp file) opens that way, and goes back to it on every reconnect.
    private func opensInFullScreen(_ session: Session) -> Bool {
        session.kind == .rdp && session.node.resolution == "Fullscreen"
    }

    /// Brings a session's tab forward, in its panel.
    func showSession(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        bringForward(session)
    }

    /// A tab that was picked or opened, and with it the keyboard, which the list keeps when a
    /// tab comes to the front by itself.
    private func bringForward(_ session: Session) {
        selectedSessionID = session.id
        selectedPanel = session.panel
        keyboardToFrontSession()
    }

    private func keyboardToFrontSession() {
        WindowKeyboard.passFromList(to: selectedSessionID, in: WindowRegistry.shared.window(for: self))
    }

    /// The next or previous tab, in the order the tab bars show them, panels included —
    /// the way across when the bars are hidden.
    func selectAdjacentSession(_ delta: Int) {
        let ordered = panels().flatMap { sessions(inPanel: $0) }
        guard !ordered.isEmpty else { return }
        let current = ordered.firstIndex { $0.id == selectedSessionID } ?? (delta > 0 ? -1 : 0)
        bringForward(ordered[((current + delta) % ordered.count + ordered.count) % ordered.count])
    }

    func selectPanel(_ panel: String) {
        selectedPanel = panel
        let inPanel = sessions.filter { $0.panel == panel }
        // The tab this panel was left on, if it is still open there; the first one otherwise.
        if let remembered = lastSelectedByPanel[panel], inPanel.contains(where: { $0.id == remembered }) {
            selectedSessionID = remembered
        } else if let first = inPanel.first {
            selectedSessionID = first.id
        }
        keyboardToFrontSession()
    }

    /// A tab closing by itself because its session ended and Settings says so. Not while
    /// quitting: the tabs open then are the ones the next launch brings back.
    func closeEndedTab(_ id: UUID) {
        guard !WindowRegistry.shared.isTerminating else { return }
        closeSession(id)
    }

    func closeSession(_ id: UUID) {
        stopReading(id)
        sessionStates[id] = nil
        sessions.removeAll { $0.id == id }
        if selectedSessionID == id {
            // Prefer a session in the current panel; otherwise the last session.
            let inPanel = sessions.last { $0.panel == selectedPanel }
            let next = inPanel ?? sessions.last
            selectedSessionID = next?.id
            selectedPanel = next?.panel
        }
    }

    /// Every other tab of the session's panel closed, the way Disconnect closes one; the
    /// kept tab comes to the front.
    func closeOtherSessions(keeping session: Session) {
        for other in sessions(inPanel: session.panel) where other.id != session.id {
            closeSession(other.id)
        }
        bringForward(session)
    }

    /// Reconnect: replace the session with a new one (fresh id) -> the view is
    /// recreated and the underlying process restarts.
    ///
    /// `fromFile`: logons to take from the file although they are in 1Password.
    /// `allowedWithoutTLS`: what the new session has in rdpAllowedWithoutTLS.
    /// select: bring the tab to the front. Off, the selection stays where it is, unless it
    /// was this tab, which then keeps it under its new id.
    func reconnect(_ session: Session, fromFile: Set<LogonPart> = [], allowedWithoutTLS: Set<String> = [],
                   select: Bool = true) {
        guard let idx = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        // A session out in full screen goes back out once it is connected again.
        let wasOut = SessionFullScreen.isOut(session.id)
        stopReading(session.id)
        // The password is read again, from the node or from 1Password, instead of reusing the
        // one captured when the tab was first opened. Editing the credentials of a failed
        // session and hitting Reconnect otherwise retried with the stale password — the only
        // way to pick up the change was closing the tab and opening it again from the sidebar.
        // Everything else (host, user, domain) is already read live from the node at connect
        // time. A temporary session has nothing stored to re-read: it keeps what it was given.
        //
        // A tab keeps its protocol, except where there was nothing to open or the connection
        // named the tool: that one opens as the connection and the list of tools are now.
        let looksAgain = session.kind.isEmpty || session.ownTool
        let now = looksAgain ? opening(session.node) : (kind: session.kind, template: session.template)
        var fresh = Session(title: session.title, kind: now.kind, node: session.node, panel: session.panel)
        fresh.template = now.template
        fresh.ownTool = looksAgain && now.kind == .externalTool
        fresh.temporary = session.temporary
        fresh.filePassword = session.filePassword
        fresh.fileGatewayPassword = session.fileGatewayPassword
        fresh.nameInTitle = session.nameInTitle
        // The tab menu's VNC choices are the tab's, so they outlast a reconnect.
        fresh.vncFits = session.vncFits
        fresh.vncViewOnly = session.vncViewOnly
        fresh.rdpReconnectWhenAvailable = session.rdpReconnectWhenAvailable
        fresh.rdpAllowedWithoutTLS = allowedWithoutTLS
        fresh.fromFile = fromFile
        prepare(&fresh)
        sessionStates[session.id] = nil
        sessionStates[fresh.id] = firstState(of: fresh.kind)
        sessions[idx] = fresh
        if select || selectedSessionID == session.id {
            selectedSessionID = fresh.id
            selectedPanel = fresh.panel
            if select { keyboardToFrontSession() }
        }
        startReading(fresh)
        if wasOut || opensInFullScreen(fresh) { SessionFullScreen.request(fresh.id, model: self) }
    }

    func duplicate(_ session: Session) {
        if session.temporary {
            connectTemporary(session.node, password: session.password)
        } else {
            connect(session.node, newTab: true)
        }
    }

    /// A connection that is not part of the configuration (see RDPLaunch and quickConnect).
    func connectTemporary(_ node: MRNGNode, password: String) {
        var session = Session(title: node.name, kind: kind(for: node), node: node,
                              panel: node.panel.isEmpty ? "General" : node.panel)
        session.temporary = true
        session.filePassword = password
        open(session, nameInTitle: .plain)
    }

    // MARK: - Quick Connect

    /// The Quick Connect field's: connect to what was typed, over `protocolType`, without
    /// adding anything to the configuration. RDP and VNC ask for the logon first, as an .rdp
    /// file does, in a sheet on `window` (the field's); both may be left empty, for a VNC
    /// server without a password. The terminal protocols ask in the terminal, HTTP needs
    /// nothing up front. `completion` gets false when the text is no address, or the logon
    /// was cancelled.
    func quickConnect(_ text: String, protocolType: String, in window: NSWindow?,
                      completion: @escaping (Bool) -> Void = { _ in }) {
        guard let address = QuickConnectAddress.parse(text) else {
            NSSound.beep()
            completion(false)
            return
        }
        let node = address.makeConnection(protocolType: protocolType)
        var entry = QuickConnectHistoryEntry(address: address.withoutProtocol, protocolType: protocolType)
        let open: (String) -> Void = { [weak self] password in
            QuickConnectHistory.remember(entry)
            self?.connectTemporary(node, password: password)
            completion(true)
        }
        let asks = protocolType == "RDP" || protocolType == "VNC"
        guard asks || protocolType == "SSH2" else { open(""); return }
        // The document window the field belongs to. In full screen the toolbar sits in a
        // window of its own, which is no place for the sheet.
        let sheetWindow = WindowRegistry.shared.window(for: self) ?? window
        let remembered = QuickConnectHistory.entries.first {
            $0.text.caseInsensitiveCompare(entry.text) == .orderedSame
        }?.onePassword
        Task { @MainActor in
            // The 1Password items whose website names the host. SSH asks in the terminal
            // as before when there are none; RDP and VNC always ask in the sheet.
            let matches = await OnePasswordService.shared.items(forHost: node.hostname, port: node.port)
            guard asks || !matches.isEmpty else { open(""); return }
            QuickConnectLogon.ask(for: node, matches: matches, remembered: remembered,
                                  note: t("QuickConnect.NotSaved"), in: sheetWindow) { answer in
                switch answer {
                case nil:
                    completion(false)
                case .typed(let password):
                    open(password)
                case .onePassword(let reference):
                    node.attributes["ExternalCredentialProvider"] = OnePasswordReference.providerName
                    node.attributes["UserViaAPI"] = reference.text
                    entry.onePassword = reference.text
                    open("")
                }
            }
        }
    }

    // MARK: - Session restore (remember open connections across launches)

    /// Key under which one file's open connections are remembered. Keyed by path because
    /// several files can be open at once, one window each — a single shared key meant the
    /// last window to touch a tab overwrote every other window's list.
    private static func sessionsKey(for path: String) -> String { "openSessions:" + path }

    /// Persist the currently open connections for the loaded file. Only node IDs
    /// + panel are written (never passwords); external-tool tabs are excluded.
    private func persistSessionState() {
        guard restoreSessions, let file = fileURL?.path else {
            if let file = fileURL?.path {
                UserDefaults.standard.removeObject(forKey: AppModel.sessionsKey(for: file))
            }
            return
        }
        let restorable: Set<Session.Kind> = [.ssh, .telnet, .http, .rdp, .vnc, .sftp]
        let open = sessions.filter { restorable.contains($0.kind) && !$0.temporary }
        let items = open.map {
            SavedSessionState.Item(nodeID: $0.node.id, sftp: $0.kind == .sftp, panel: $0.panel)
        }
        let sel = frontSession
        let state = SavedSessionState(
            file: file,
            items: items,
            selectedNodeID: sel.map { $0.node.id },
            selectedSftp: sel?.kind == .sftp,
            selectedPanel: selectedPanel
        )
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: AppModel.sessionsKey(for: file))
        }
    }

    /// Reopen the connections saved from the previous launch, if the setting is
    /// on and the saved state belongs to the file that just loaded. Nodes that
    /// no longer exist in the file are skipped.
    private func restoreOpenSessions() {
        guard restoreSessions, let file = fileURL?.path else { return }
        var blob = UserDefaults.standard.data(forKey: AppModel.sessionsKey(for: file))
        if blob == nil {
            // Written by versions before the key was split per file; consume it once.
            if let legacy = UserDefaults.standard.data(forKey: "openSessions"),
               let state = try? JSONDecoder().decode(SavedSessionState.self, from: legacy),
               state.file == file {
                blob = legacy
                UserDefaults.standard.removeObject(forKey: "openSessions")
            }
        }
        guard let data = blob,
              let state = try? JSONDecoder().decode(SavedSessionState.self, from: data),
              state.file == file else { return }
        for item in state.items {
            guard let node = node(byID: item.nodeID), !node.isContainer else { continue }
            // Every saved tab comes back, two of one connection included.
            if item.sftp { openSFTP(node) } else { connect(node, newTab: true) }
        }
        if let sn = state.selectedNodeID,
           let match = sessions.first(where: { $0.node.id == sn && ($0.kind == .sftp) == state.selectedSftp }) {
            selectedSessionID = match.id
        }
        if let p = state.selectedPanel { selectedPanel = p }
    }

    // MARK: - External Tools

    /// The External Tool an IntApp connection names (its ExtApp), as mRemoteNG matches it:
    /// by display name, ignoring case.
    func externalTool(named name: String) -> ExternalTool? {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        return externalTools.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// Run an external tool in a terminal tab (via /bin/sh -lc).
    func runTool(_ tool: ExternalTool, on node: MRNGNode) {
        var session = Session(title: "\(tool.name): \(node.name)", kind: .externalTool, node: node,
                              panel: node.panel.isEmpty ? "General" : node.panel)
        session.template = tool.commandLine
        open(session, nameInTitle: Session.NameInTitle(prefix: "\(tool.name): "))
    }

    /// Open an SFTP tab (a terminal running sftp) for an SSH connection.
    func openSFTP(_ node: MRNGNode) {
        guard !node.isContainer else { return }
        let session = Session(title: node.name + " (SFTP)", kind: .sftp, node: node,
                              panel: node.panel.isEmpty ? "General" : node.panel)
        open(session, nameInTitle: Session.NameInTitle(suffix: " (SFTP)"))
    }

    func renameSession(_ id: UUID, to title: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }), !title.isEmpty else { return }
        sessions[idx].title = title
        sessions[idx].nameInTitle = nil
    }

    /// Called by the terminal coordinator when the remote shell emits an OSC
    /// 0/1/2 title (typical zsh precmd: "user@host:cwd"). Gated by a setting.
    func updateTitleFromTerminal(_ id: UUID, _ title: String) {
        guard updateTabTitleFromTerminal else { return }
        renameSession(id, to: title)
    }

    /// Send Ctrl+Alt+Del to the given RDP or VNC session.
    func sendCtrlAltDel(_ session: Session) {
        NotificationCenter.default.post(name: .mrngSendCAD, object: session.id)
        // The password is typed next.
        if session.id == selectedSessionID { keyboardToFrontSession() }
    }

    func promptAndRename(_ session: Session) {
        let alert = NSAlert()
        alert.messageText = t("Rename.Title")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = session.title
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addCancelButton(withTitle: t("Delete.Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            renameSession(session.id, to: field.stringValue)
        }
    }

    // MARK: - Tree (expansion / visibility)

    /// Visible rows (DFS). When search is active -> filter (matching connections + their parent folders).
    func visibleRows() -> [FlatRow] {
        guard let doc else { return [] }
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()

        if q.isEmpty {
            var out: [FlatRow] = []
            func walk(_ node: MRNGNode, depth: Int) {
                out.append(FlatRow(node: node, depth: depth))
                if node.isContainer && expandedIDs.contains(node.id) {
                    for child in node.children { walk(child, depth: depth + 1) }
                }
            }
            for root in doc.roots { walk(root, depth: 0) }
            return out
        }

        // Filtering: include matching nodes + their ancestors (context).
        // Search also matches Panel. If a FOLDER matches, include its whole subtree.
        func matches(_ n: MRNGNode) -> Bool {
            n.name.lowercased().contains(q)
                || n.hostname.lowercased().contains(q)
                || n.protocolType.lowercased().contains(q)
                || n.descr.lowercased().contains(q)
                || n.panel.lowercased().contains(q)
        }
        var keep = Set<String>()
        @discardableResult
        func mark(_ n: MRNGNode, ancestorMatched: Bool) -> Bool {
            let effectiveMatch = matches(n) || ancestorMatched
            var childMatch = false
            for c in n.children where mark(c, ancestorMatched: effectiveMatch) { childMatch = true }
            if effectiveMatch || childMatch {
                keep.insert(n.id)
                return true
            }
            return false
        }
        doc.roots.forEach { mark($0, ancestorMatched: false) }

        var out: [FlatRow] = []
        func emit(_ n: MRNGNode, depth: Int) {
            guard keep.contains(n.id) else { return }
            out.append(FlatRow(node: n, depth: depth))
            for c in n.children { emit(c, depth: depth + 1) }
        }
        doc.roots.forEach { emit($0, depth: 0) }
        return out
    }

    func toggleExpanded(_ id: String) {
        if expandedIDs.contains(id) { expandedIDs.remove(id) } else { expandedIDs.insert(id) }
    }

    func expandAll() {
        guard let doc else { return }
        expandedIDs = Set(doc.allNodes().filter { $0.isContainer }.map { $0.id })
    }

    func collapseAll() {
        expandedIDs = []
    }

    private func expandedKey() -> String? {
        fileURL.map { AppModel.expandedKey(for: $0.path) }
    }

    private static func expandedKey(for path: String) -> String { "expanded:" + path }

    private func saveExpanded() {
        guard let key = expandedKey() else { return }
        UserDefaults.standard.set(Array(expandedIDs), forKey: key)
    }

    /// Load saved state; if none, fall back to the Expanded attribute from the XML.
    private func loadExpanded(for doc: ConfCons) {
        if let key = expandedKey(), let saved = UserDefaults.standard.array(forKey: key) as? [String] {
            expandedIDs = Set(saved)
        } else {
            expandedIDs = Set(doc.allNodes()
                .filter { $0.isContainer && $0.attributes["Expanded"] == "true" }
                .map { $0.id })
        }
    }
}
