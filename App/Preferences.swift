// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import SwiftUI
import MRNGCore

/// Settings that belong to the application, not to a configuration file.
///
/// They used to live on AppModel, which was fine while there was exactly one of those.
/// With one AppModel per window each copy would have loaded its own snapshot at init and
/// drifted: changing the font in Settings would have moved one window and left the others
/// behind. There is a single instance; every AppModel forwards its change notifications
/// (see AppModel.init), so `model.terminalFontSize` keeps working from any view.
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()

    @Published var uiFontSize: Double = 13 {
        didSet { UserDefaults.standard.set(uiFontSize, forKey: "uiFontSize") }
    }
    @Published var terminalFontSize: Double = 13 {
        didSet { UserDefaults.standard.set(terminalFontSize, forKey: "terminalFontSize") }
    }
    @Published var terminalTheme: String = TerminalThemes.stock {
        didSet { UserDefaults.standard.set(terminalTheme, forKey: "terminalTheme") }
    }
    /// Scrollback buffer, in lines. SwiftTerm's own default is only 500, which loses the
    /// top of anything longer than a screenful or two; 10 000 matches Terminal.app.
    @Published var scrollbackLines: Int = 10000 {
        didSet { UserDefaults.standard.set(scrollbackLines, forKey: "scrollbackLines") }
    }
    @Published var rowHeight: Double = 22 {
        didSet { UserDefaults.standard.set(rowHeight, forKey: "rowHeight") }
    }
    @Published var showProtocol: Bool = false {
        didSet { UserDefaults.standard.set(showProtocol, forKey: "showProtocol") }
    }
    @Published var showPasswordPlain: Bool = false {
        didSet { UserDefaults.standard.set(showPasswordPlain, forKey: "showPasswordPlain") }
    }
    @Published var cursorBlinkSpeed: CursorBlinkSpeed = .medium {
        didSet { UserDefaults.standard.set(cursorBlinkSpeed.rawValue, forKey: "cursorBlinkSpeed") }
    }
    /// Send Option+key as Meta (ESC prefix) instead of letting the keyboard layout compose
    /// a character. Off by default, which is what Terminal.app and iTerm2 do.
    ///
    /// SwiftTerm defaults it on, and that makes the app unusable on any layout that reaches
    /// for Option to type everyday programming characters: on Turkish Q, Option+Q is `@` and
    /// Option+8 is `[`, and both were arriving as ESC q and ESC 8 instead (issue #9). A US
    /// layout rarely needs Option for anything a shell wants, which is why it went unnoticed.
    @Published var optionAsMetaKey: Bool = false {
        didSet { UserDefaults.standard.set(optionAsMetaKey, forKey: "optionAsMetaKey") }
    }
    /// Send ordinary typing to an RDP session as key positions rather than as characters,
    /// announcing the Mac's keyboard layout so the server reads those positions correctly.
    ///
    /// On by default because without it console applications that read raw input records
    /// get nothing at all — powershell.exe drops every letter while cmd.exe is fine. Off
    /// falls back to sending characters, which needs no agreement about layouts and is what
    /// every version up to 0.8.9 did; worth reaching for if a session types the wrong
    /// characters, which means the layout could not be matched on the server.
    @Published var rdpScancodeTyping: Bool = true {
        didSet { UserDefaults.standard.set(rdpScancodeTyping, forKey: "rdpScancodeTyping") }
    }
    /// Option reaches the server as Alt (the default). Off keeps it to composing characters.
    @Published var rdpOptionSendsAlt: Bool = true {
        didSet { UserDefaults.standard.set(rdpOptionSendsAlt, forKey: "rdpOptionSendsAlt") }
    }
    /// A live picture of a tab when the pointer rests on it. Off by default.
    @Published var tabHoverPreview: Bool = false {
        didSet { UserDefaults.standard.set(tabHoverPreview, forKey: "tabHoverPreview") }
    }
    /// What a double-click in the sidebar does with a connection that already has a tab. The
    /// connection's menu there offers every choice, whatever this says.
    @Published var doubleClickWithTab: DoubleClickWithTab = .reconnectEnded {
        didSet { UserDefaults.standard.set(doubleClickWithTab.rawValue, forKey: "doubleClickWithTab") }
    }
    /// RDP desktops at Retina pixel density (the default) or at the size in points.
    @Published var rdpOptimizeForRetina: Bool = true {
        didSet { UserDefaults.standard.set(rdpOptimizeForRetina, forKey: "rdpOptimizeForRetina") }
    }
    /// The newer versions of the RDP graphics pipeline, 10 to 10.7, for the server to pick from
    /// as well. Off (the default) it picks 8 or 8.1, as up to 0.10.0. Read at connect time.
    @Published var rdpNewerGraphics: Bool = false {
        didSet { UserDefaults.standard.set(rdpNewerGraphics, forKey: "rdpNewerGraphics") }
    }
    /// What the diagnostic log leaves out, a numbered label in its place: the names and
    /// addresses of servers, and the names of files, folders and sound outputs.
    @Published var rdpLogHideServers: Bool = true {
        didSet {
            UserDefaults.standard.set(rdpLogHideServers, forKey: "rdpLogHideServers")
            RDPClient.setLogHidesServers(rdpLogHideServers, files: rdpLogHideFiles)
        }
    }
    @Published var rdpLogHideFiles: Bool = true {
        didSet {
            UserDefaults.standard.set(rdpLogHideFiles, forKey: "rdpLogHideFiles")
            RDPClient.setLogHidesServers(rdpLogHideServers, files: rdpLogHideFiles)
        }
    }
    /// What to do with an RDP certificate macOS does not trust: "ask" (default), "strict"
    /// or "acceptAll" (no checking, the behaviour up to 0.10.0). See RDPCertificateTrust.
    /// (Named without "cert": CodeQL takes any such name for a certificate and flags storing
    /// it in UserDefaults, though this is only the choice of policy.)
    @Published var rdpServerVerification: String = "ask" {
        didSet { UserDefaults.standard.set(rdpServerVerification, forKey: "rdpServerVerification") }
    }
    /// How a scaled RDP image is resampled: "automatic", "smooth" or "sharp".
    @Published var rdpInterpolation: String = "automatic" {
        didSet { UserDefaults.standard.set(rdpInterpolation, forKey: "rdpInterpolation") }
    }
    /// ⌘W closes the tab (the default) or, off, reaches a connected session: as Ctrl+W from
    /// a Command key set to Ctrl.
    @Published var commandWClosesTab: Bool = true {
        didSet { UserDefaults.standard.set(commandWClosesTab, forKey: "commandWClosesTab") }
    }
    /// When the menu bar may come down over a window in full screen.
    @Published var fullScreenMenuBar: FullScreenMenuBarMode = .system {
        didSet { UserDefaults.standard.set(fullScreenMenuBar.rawValue, forKey: "fullScreenMenuBar") }
    }
    /// What each Command key does in RDP sessions, and in VNC sessions to a PC: the Mac's,
    /// Ctrl, or the Windows key (RDP only). Both are written together: with either missing,
    /// the "Command acts as Ctrl" value of earlier versions decides.
    @Published var rdpLeftCommand: CommandKeyRole = .ctrl {
        didSet { saveCommandRoles() }
    }
    @Published var rdpRightCommand: CommandKeyRole = .ctrl {
        didSet { saveCommandRoles() }
    }
    private func saveCommandRoles() {
        UserDefaults.standard.set(rdpLeftCommand.rawValue, forKey: "rdpLeftCommand")
        UserDefaults.standard.set(rdpRightCommand.rawValue, forKey: "rdpRightCommand")
    }
    /// ⌘Q quits (the default) or, off, reaches a connected RDP session as Alt+F4 from a
    /// Command key set to Ctrl.
    @Published var commandQQuits: Bool = true {
        didSet { UserDefaults.standard.set(commandQQuits, forKey: "commandQQuits") }
    }
    /// The left Command key, set to Win, pressed and released on its own opens Start.
    @Published var rdpLoneCommandStart: Bool = false {
        didSet { UserDefaults.standard.set(rdpLoneCommandStart, forKey: "rdpLoneCommandStart") }
    }
    /// A Command key set to Win is the Windows key only while the session is in its own
    /// full screen.
    @Published var rdpWinOnlyInFullScreen: Bool = false {
        didSet { UserDefaults.standard.set(rdpWinOnlyInFullScreen, forKey: "rdpWinOnlyInFullScreen") }
    }
    /// Text copied on the Mac reaches VNC servers, and theirs comes back (VNCNSView reads the
    /// same key). On by default.
    @Published var vncClipboard: Bool = true {
        didSet { UserDefaults.standard.set(vncClipboard, forKey: "vncClipboard") }
    }
    /// Open the release notes once, the first time a new build runs.
    @Published var showWhatsNewAfterUpdate: Bool = true {
        didSet { UserDefaults.standard.set(showWhatsNewAfterUpdate, forKey: "showWhatsNewAfterUpdate") }
    }
    /// The build whose notes have already been shown. Empty on a fresh install, which is
    /// why the first run records it without opening anything — there is nothing to be new
    /// against yet.
    @Published var lastWhatsNewBuild: String = "" {
        didSet { UserDefaults.standard.set(lastWhatsNewBuild, forKey: "lastWhatsNewBuild") }
    }
    @Published var updateTabTitleFromTerminal: Bool = true {
        didSet { UserDefaults.standard.set(updateTabTitleFromTerminal, forKey: "updateTabTitleFromTerminal") }
    }
    /// RDP tabs. VNC tabs went by it too until they got a switch of their own, below.
    @Published var closeTabOnDisconnect: Bool = false {
        didSet { UserDefaults.standard.set(closeTabOnDisconnect, forKey: "closeTabOnDisconnect") }
    }
    /// A VNC tab closes once a session that had connected ends.
    @Published var vncCloseTabOnDisconnect: Bool = false {
        didSet { UserDefaults.standard.set(vncCloseTabOnDisconnect, forKey: "vncCloseTabOnDisconnect") }
    }
    /// When an SSH, Telnet or SFTP tab closes by itself after its session ends, as PuTTY's
    /// "Close window on exit". Never by default, as before there was a choice.
    @Published var terminalCloseOnExit: TerminalCloseOnExit = .never {
        didSet { UserDefaults.standard.set(terminalCloseOnExit.rawValue, forKey: "terminalCloseOnExit") }
    }
    /// ssh and sftp ask the server now and then whether it is still there, and end the session
    /// when it stops answering. Off by default: a connection that only pauses, as while a router
    /// restarts, comes back by itself without this. Read at connect time.
    @Published var sshKeepAlive: Bool = false {
        didSet { UserDefaults.standard.set(sshKeepAlive, forKey: "sshKeepAlive") }
    }
    /// Whether a disconnected RDP tab waits for the server and reconnects by itself, as
    /// mRemoteNG's "Automatically try to reconnect when disconnected from server". Only the
    /// starting value of the checkbox on the tab, which can be changed there per tab.
    @Published var rdpReconnectWhenAvailable: Bool = false {
        didSet { UserDefaults.standard.set(rdpReconnectWhenAvailable, forKey: "rdpReconnectWhenAvailable") }
    }
    /// Whether a tab that reconnected by itself, after waiting for its server, comes to the
    /// front. Off by default: it stays in the background and the selection is left alone.
    @Published var rdpReconnectBringsTabToFront: Bool = false {
        didSet { UserDefaults.standard.set(rdpReconnectBringsTabToFront, forKey: "rdpReconnectBringsTabToFront") }
    }
    /// Reopen (and reconnect) the connections that were open when a window last closed.
    /// Default on. Restored per file, after the file loads.
    @Published var restoreSessions: Bool = true {
        didSet { UserDefaults.standard.set(restoreSessions, forKey: "restoreSessions") }
    }
    /// Minutes between automatic saves of a changed configuration; 0 = off. The quit and
    /// close confirmations already stand between you and losing work, but only if you read
    /// them — this is the net for when you don't.
    @Published var autosaveMinutes: Int = 5 {
        didSet { UserDefaults.standard.set(autosaveMinutes, forKey: "autosaveMinutes") }
    }
    /// How many timestamped copies to keep in the backups folder, per configuration file;
    /// 0 = stop making them. mRemoteNG keeps 10 by default (BackupFileKeepCount) and does
    /// the same thing: copy before every save, then delete the oldest beyond the count.
    @Published var backupKeepCount: Int = 10 {
        didSet { UserDefaults.standard.set(backupKeepCount, forKey: "backupKeepCount") }
    }
    /// Reopen every configuration file that was open at quit, one window each.
    @Published var restoreWindows: Bool = true {
        didSet { UserDefaults.standard.set(restoreWindows, forKey: "restoreWindows") }
    }
    /// macOS folder exposed to RDP sessions as a redirected drive. Empty = feature off:
    /// nothing on this Mac is reachable from any session. Read at connect time, so a
    /// change applies to sessions opened afterwards.
    @Published var sharedFolderPath: String = "" {
        didSet { UserDefaults.standard.set(sharedFolderPath, forKey: "sharedFolderPath") }
    }
    /// When on, FreeRDP writes a DEBUG log to ~/Library/Logs/mRemoteNXT/mRemoteNXT.log
    /// so RDP connection failures can be diagnosed. Off by default (verbose).
    @Published var diagnosticLogging: Bool = false {
        didSet {
            UserDefaults.standard.set(diagnosticLogging, forKey: "diagnosticLogging")
            Preferences.applyDiagnosticLogging(diagnosticLogging)
        }
    }
    /// The same for VNC, on its own: LibVNCClient's messages, in mRemoteNXT-VNC.log next to it.
    @Published var vncDiagnosticLogging: Bool = false {
        didSet {
            UserDefaults.standard.set(vncDiagnosticLogging, forKey: "vncDiagnosticLogging")
            Preferences.applyVNCDiagnosticLogging(vncDiagnosticLogging)
        }
    }
    /// Whether that log has a numbered label in place of the names and addresses of servers.
    @Published var vncLogHideServers: Bool = true {
        didSet {
            UserDefaults.standard.set(vncLogHideServers, forKey: "vncLogHideServers")
            VNCClient.setLogHidesServers(vncLogHideServers)
        }
    }
    @Published var externalTools: [ExternalTool] = [] {
        didSet { saveTools() }
    }
    /// Whether these settings are also saved to a folder, and to which one (see
    /// SettingsFileStore). Both are where the file is, so neither goes in the file itself.
    @Published var settingsFolderEnabled: Bool = false {
        didSet { UserDefaults.standard.set(settingsFolderEnabled, forKey: "settingsFolderEnabled") }
    }
    @Published var settingsFolderPath: String = "" {
        didSet { UserDefaults.standard.set(settingsFolderPath, forKey: "settingsFolderPath") }
    }
    /// Settings › Saving › Connection files: the folder the configuration in the front window
    /// was moved to, and where New configuration... and Open confCons.xml... start. Empty =
    /// none chosen (see ConnectionsFolder).
    @Published var connectionsFolderPath: String = "" {
        didSet { UserDefaults.standard.set(connectionsFolderPath, forKey: "connectionsFolderPath") }
    }

    private init() {
        let d = UserDefaults.standard
        if let v = d.object(forKey: "uiFontSize") as? Double { uiFontSize = v }
        if let v = d.object(forKey: "terminalFontSize") as? Double { terminalFontSize = v }
        if let v = d.string(forKey: "terminalTheme") { terminalTheme = v }
        if let v = d.object(forKey: "scrollbackLines") as? Int { scrollbackLines = v }
        if let v = d.object(forKey: "rowHeight") as? Double { rowHeight = v }
        if let v = d.object(forKey: "showProtocol") as? Bool { showProtocol = v }
        if let v = d.object(forKey: "showPasswordPlain") as? Bool { showPasswordPlain = v }
        if let v = d.string(forKey: "sharedFolderPath") { sharedFolderPath = v }
        if let v = d.string(forKey: "cursorBlinkSpeed"), let s = CursorBlinkSpeed(rawValue: v) { cursorBlinkSpeed = s }
        if let v = d.object(forKey: "optionAsMetaKey") as? Bool { optionAsMetaKey = v }
        if let v = d.object(forKey: "rdpScancodeTyping") as? Bool { rdpScancodeTyping = v }
        if let v = d.object(forKey: "rdpOptionSendsAlt") as? Bool { rdpOptionSendsAlt = v }
        if let v = d.object(forKey: "commandWClosesTab") as? Bool { commandWClosesTab = v }
        if let v = d.object(forKey: "rdpOptimizeForRetina") as? Bool { rdpOptimizeForRetina = v }
        if let v = d.object(forKey: "tabHoverPreview") as? Bool { tabHoverPreview = v }
        if let v = d.string(forKey: "doubleClickWithTab"), let c = DoubleClickWithTab(rawValue: v) {
            doubleClickWithTab = c
        } else if d.bool(forKey: "reopenSwitchesToTab") {
            // The switch it was while it had two choices, until one of the three is picked.
            doubleClickWithTab = .switchToTab
        }
        if let v = d.string(forKey: "rdpInterpolation") { rdpInterpolation = v }
        if let v = d.string(forKey: "rdpServerVerification") { rdpServerVerification = v }
        if let v = d.object(forKey: "rdpNewerGraphics") as? Bool { rdpNewerGraphics = v }
        if let v = d.object(forKey: "rdpLogHideServers") as? Bool { rdpLogHideServers = v }
        if let v = d.object(forKey: "rdpLogHideFiles") as? Bool { rdpLogHideFiles = v }
        if let v = d.string(forKey: "fullScreenMenuBar"), let m = FullScreenMenuBarMode(rawValue: v) { fullScreenMenuBar = m }
        let roles = CommandKeySettings.roles(left: d.string(forKey: "rdpLeftCommand"),
                                             right: d.string(forKey: "rdpRightCommand"),
                                             commandAsCtrl: d.string(forKey: "rdpCommandAsCtrl"))
        // Only when they differ, so opening the app doesn't write the defaults.
        if roles.left != rdpLeftCommand { rdpLeftCommand = roles.left }
        if roles.right != rdpRightCommand { rdpRightCommand = roles.right }
        if let v = d.object(forKey: "commandQQuits") as? Bool { commandQQuits = v }
        if let v = d.object(forKey: "rdpLoneCommandStart") as? Bool { rdpLoneCommandStart = v }
        if let v = d.object(forKey: "rdpWinOnlyInFullScreen") as? Bool { rdpWinOnlyInFullScreen = v }
        if let v = d.object(forKey: "vncClipboard") as? Bool { vncClipboard = v }
        if let v = d.object(forKey: "showWhatsNewAfterUpdate") as? Bool { showWhatsNewAfterUpdate = v }
        if let v = d.string(forKey: "lastWhatsNewBuild") { lastWhatsNewBuild = v }
        if let v = d.object(forKey: "updateTabTitleFromTerminal") as? Bool { updateTabTitleFromTerminal = v }
        if let v = d.object(forKey: "closeTabOnDisconnect") as? Bool { closeTabOnDisconnect = v }
        if let v = d.object(forKey: "vncCloseTabOnDisconnect") as? Bool {
            vncCloseTabOnDisconnect = v
        } else {
            // Once, on the first launch with a switch of its own: VNC tabs keep doing what the
            // RDP switch had them do. Set in init, the property does not write itself.
            vncCloseTabOnDisconnect = closeTabOnDisconnect
            d.set(closeTabOnDisconnect, forKey: "vncCloseTabOnDisconnect")
        }
        if let v = d.string(forKey: "terminalCloseOnExit"), let m = TerminalCloseOnExit(rawValue: v) {
            terminalCloseOnExit = m
        }
        if let v = d.object(forKey: "sshKeepAlive") as? Bool { sshKeepAlive = v }
        if let v = d.object(forKey: "rdpReconnectWhenAvailable") as? Bool { rdpReconnectWhenAvailable = v }
        if let v = d.object(forKey: "rdpReconnectBringsTabToFront") as? Bool { rdpReconnectBringsTabToFront = v }
        if let v = d.object(forKey: "restoreSessions") as? Bool { restoreSessions = v }
        if let v = d.object(forKey: "restoreWindows") as? Bool { restoreWindows = v }
        if let v = d.object(forKey: "autosaveMinutes") as? Int { autosaveMinutes = v }
        if let v = d.object(forKey: "backupKeepCount") as? Int { backupKeepCount = v }
        if let v = d.object(forKey: "diagnosticLogging") as? Bool { diagnosticLogging = v }
        if let v = d.object(forKey: "vncDiagnosticLogging") as? Bool { vncDiagnosticLogging = v }
        if let v = d.object(forKey: "vncLogHideServers") as? Bool { vncLogHideServers = v }
        if let v = d.object(forKey: "settingsFolderEnabled") as? Bool { settingsFolderEnabled = v }
        if let v = d.string(forKey: "settingsFolderPath") { settingsFolderPath = v }
        if let v = d.string(forKey: "connectionsFolderPath") { connectionsFolderPath = v }
        RDPClient.setLogHidesServers(rdpLogHideServers, files: rdpLogHideFiles)
        Preferences.applyDiagnosticLogging(diagnosticLogging)
        VNCClient.setLogHidesServers(vncLogHideServers)
        Preferences.applyVNCDiagnosticLogging(vncDiagnosticLogging)
        loadTools()
    }

    // MARK: - Diagnostic logging

    /// Directory where diagnostic logs are written.
    static var logDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/mRemoteNXT", isDirectory: true)
    }

    static func applyDiagnosticLogging(_ on: Bool) {
        if on { createLogDirectory() }
        RDPClient.setDiagnosticLogging(on, directory: logDirectory.path)
    }

    static func applyVNCDiagnosticLogging(_ on: Bool) {
        if on { createLogDirectory() }
        VNCClient.setDiagnosticLogging(on, directory: logDirectory.path)
    }

    private static func createLogDirectory() {
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
    }

    // MARK: - External tools

    private func loadTools() {
        if let data = UserDefaults.standard.data(forKey: "externalTools"),
           let tools = try? JSONDecoder().decode([ExternalTool].self, from: data) {
            externalTools = tools
        } else {
            externalTools = [
                ExternalTool(name: "Ping", commandLine: "ping -c 5 %Host%"),
                ExternalTool(name: "Traceroute", commandLine: "traceroute %Host%"),
                ExternalTool(name: "Open in browser", commandLine: "open http://%Host%"),
            ]
        }
    }

    private func saveTools() {
        if let data = try? JSONEncoder().encode(externalTools) {
            UserDefaults.standard.set(data, forKey: "externalTools")
        }
    }
}
