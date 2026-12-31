// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import Sparkle

@main
struct MRemoteApp: App {
    @StateObject private var lang = LanguageManager.shared
    @NSApplicationDelegateAdaptor(QuitGuardDelegate.self) private var appDelegate

    // Sparkle auto-updater. Held for the app's lifetime (no AppDelegate in a
    // SwiftUI app). startingUpdater: true starts it now and schedules the
    // automatic background checks (interval from SUScheduledCheckInterval).
    private let updaterController: SPUStandardUpdaterController

    init() {
        MRemoteApp.raiseFileDescriptorLimit()
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        // Faster tooltips (macOS default is around 2 seconds).
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])
        // SwiftUI's Settings scene refuses manual resize; we use a Window(id:)
        // for preferences instead. Disable automatic window tabbing so the
        // preferences window can't be merged into a tab group (must be in init,
        // applicationDidFinishLaunching is too late).
        NSWindow.allowsAutomaticWindowTabbing = false
        // Load OpenSSL's legacy provider so NTLM (MD4) works for RDP against
        // non-AD Windows hosts — otherwise NLA fails with a misleading
        // "transport failed". Must run before the first connection.
        // VNC depends on it as well: the VNC password logon is DES, also in the legacy
        // provider, and LibVNCClient unloads the providers it loads around each use. This
        // load lasts for the whole process, so that unload never takes the default provider
        // away; without it, every TLS connection after a first VNC password logon fails
        // ("Could not create new SSL context").
        RDPClient.initCrypto()
        // Files copied in a remote session become pasteable in the Finder through a File
        // Provider domain; it has to be registered before the first copy arrives.
        RemoteClipboardServer.shared.start()
    }

    /// macOS hands a GUI app a soft limit of 256 open file descriptors, and an RDP session
    /// is expensive in them: every WinPR event, message queue and channel is a pipe, so
    /// seven of them plus a few terminals sit right on the ceiling. The session that crosses
    /// it fails deep inside the connect — "MessageQueue_New failed!", then
    /// ERRCONNECT_POST_CONNECT_FAILED — which reads like a server problem and is not one.
    /// Measured on a real tree: highest descriptor in use 255, limit 256, the seventh RDP
    /// tab dead. The hard limit is kern.maxfilesperproc (92160 here), so there is room.
    private static func raiseFileDescriptorLimit() {
        var lim = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &lim) == 0 else { return }
        let wanted: rlim_t = 8192
        guard lim.rlim_cur < wanted else { return }
        lim.rlim_cur = min(wanted, lim.rlim_max)
        setrlimit(RLIMIT_NOFILE, &lim)
    }

    var body: some Scene {
        // One window per configuration file, each with its own AppModel: separate trees,
        // separate tabs, separate master password — so two files can be open side by side,
        // or on two monitors. The WindowRequest says which file a window opens.
        WindowGroup(for: WindowRequest.self) { $request in
            DocumentWindow(request: request)
                .environmentObject(lang)
                .frame(minWidth: 900, minHeight: 560)
        }
        // An .rdp file or rdp:// link never makes a window of this scene. `matching:` on a
        // scene names the events SwiftUI opens a NEW instance of it for, and with ["*"] every
        // open made one: a spare document window that found its file already open and closed
        // itself again. Two windows sharing one toolbar, one appearing and vanishing,
        // ended in NSToolbar's index-out-of-range exception (a crash) when it happened inside
        // the credentials alert. The open goes to an existing window instead (its view
        // prefers "*"), or with none open to the app delegate, where RDPLaunch makes one.
        .handlesExternalEvents(matching: [])
        .commands {
            MRNGCommands(updater: updaterController.updater, language: lang.choice)
        }

        // A real Window (not the Settings scene) so it can be resized manually.
        Window(t("Settings.Title"), id: "preferences") {
            SettingsView()
                .environmentObject(lang)
        }
        .windowResizability(.contentMinSize)
        // Without this SwiftUI picks this scene for an .rdp open once the document scene
        // declines it, and Settings pops up.
        .handlesExternalEvents(matching: [])
    }
}

/// One document window. Owns the model; SwiftUI creates a fresh one per window.
struct DocumentWindow: View {
    let request: WindowRequest?
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView()
            .environmentObject(model)
            .background(WindowChrome(fileURL: model.fileURL, isEdited: model.dirty, model: model))
            // Publishes this window's model to the menu bar while it is frontmost.
            .focusedSceneValue(\.appModel, model)
            // Observed, unlike the value above: menu titles that follow the model's state.
            .focusedSceneObject(model)
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onOpenURL { url in RDPLaunch.open([url], preferring: model) }
            .onAppear {
                // Opening a window is a view-only action; hand it to the router so the menu
                // bar and the launch-time restore can open windows too.
                WindowRouter.shared.openWindowAction = openWindow
                model.start(request: request)
                WindowRouter.shared.restoreWindowsOnce()
            }
    }
}

/// The menu bar. Built once for the whole app, so it acts on whichever window is frontmost
/// (`@FocusedValue`) rather than on a model of its own.
struct MRNGCommands: Commands {
    let updater: SPUUpdater
    /// Not read: taking the current language as a value is what makes SwiftUI rebuild the
    /// menu titles when it changes.
    let language: LanguageManager.Choice

    @FocusedValue(\.appModel) private var model: AppModel?
    @FocusedObject private var observedModel: AppModel?

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(t("Menu.About")) { AboutPanel.show() }
            Divider()
            CheckForUpdatesView(updater: updater)
        }
        CommandGroup(replacing: .appSettings) {
            Button(t("Settings.Title")) { openPreferences() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .help) {
            Button(t("Menu.HelpWindow")) { HelpWindow.show() }
            Button(t("Menu.WhatsNew")) { WhatsNewWindow.show() }
            Divider()
            Button(t("Menu.ViewOnGitHub")) {
                open("https://github.com/cremenescu/mRemoteNXT")
            }
            Button(t("Menu.Reddit")) {
                open("https://www.reddit.com/r/mRemoteNXT/")
            }
            Button(t("Menu.ReportIssue")) {
                open("https://github.com/cremenescu/mRemoteNXT/issues/new")
            }
            Button(t("Menu.EmailAuthor")) {
                open("mailto:razvan@cremenescu.ro")
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(t("Menu.NewWindow")) { WindowRouter.shared.newWindow() }
                .keyboardShortcut("n")
            Button(t("Menu.NewFile")) { WindowRouter.shared.newDocumentPanel(preferring: model) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(t("Menu.OpenFile")) { WindowRouter.shared.openFilePanel(preferring: model) }
                .keyboardShortcut("o")
            Divider()
            Button(t("Menu.ImportRoyalTS")) { model?.importRoyalTSPanel() }
                .disabled(model?.doc == nil)
            Button(t("Menu.ImportRDP")) { model?.importRDPFilesPanel() }
                .disabled(model?.doc == nil)
            // The app's settings, so with no window open as well.
            Button(t("Menu.ImportSettings")) { SettingsFileUI.importSettings() }
            Button(t("Menu.ExportSettings")) { SettingsFileUI.exportSettings() }
            Divider()
            // Cmd+W closes a tab, as in Safari — it used to close the window and take every
            // open connection down with it, one key away from Cmd+Q.
            Button(t("Menu.CloseTab")) { closeTab() }
                .keyboardShortcut("w")
            Button(t("Menu.CloseWindow")) { closeWindow() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            Button(t("Menu.CloseFile")) { model?.closeDocument() }
                .disabled(model?.doc == nil)
        }
        CommandGroup(after: .saveItem) {
            Button(t("Menu.Save")) { model?.save() }
                .keyboardShortcut("s")
                .disabled(model?.dirty != true)
        }
        CommandGroup(after: .toolbar) {
            // By hand and not with ToolbarCommands(), whose Hide Toolbar takes the ⌥⌘T below.
            Button(t("Menu.CustomizeToolbar")) {
                if let model { WindowRegistry.shared.window(for: model)?.runToolbarCustomizationPalette(nil) }
            }
            .disabled(observedModel == nil)
            Divider()
            Button(t("Toolbar.ExpandAll")) { model?.expandAll() }
                .disabled(observedModel?.doc == nil)
            Button(t("Toolbar.CollapseAll")) { model?.collapseAll() }
                .disabled(observedModel?.doc == nil)
            Button(t("Menu.SortAlphabetically")) { model?.asksToSort = true }
                .disabled(observedModel?.doc == nil)
            Divider()
            Button(t("Menu.ZoomIn")) { model?.zoomTerminal(+1) }
                .keyboardShortcut("=", modifiers: .command)
            Button(t("Menu.ZoomOut")) { model?.zoomTerminal(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Divider()
            // ⌥⌘ rather than ⇧⌘: in an RDP session Command stands in for Ctrl, and these
            // menu shortcuts are taken before the session sees them — ⇧⌘T would be the
            // remote browser's Ctrl+Shift+T.
            Button(observedModel?.tabBarsHidden == true ? t("Menu.ShowTabBars") : t("Menu.HideTabBars")) {
                observedModel?.tabBarsHidden.toggle()
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(observedModel == nil)
            // Not ⌃Tab: Windows applications use Ctrl+Tab themselves.
            Button(t("Menu.NextTab")) { model?.selectAdjacentSession(+1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(observedModel?.sessions.isEmpty != false)
            Button(t("Menu.PreviousTab")) { model?.selectAdjacentSession(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(observedModel?.sessions.isEmpty != false)
        }
    }

    /// Close the selected tab; with none open (or in an auxiliary window such as Settings)
    /// fall back to closing the window, which runs the same confirmation the red button does.
    private func closeTab() {
        if let model, let id = model.selectedSessionID {
            model.closeSession(id)
            return
        }
        closeWindow()
    }

    private func closeWindow() {
        NSApp.keyWindow?.performClose(nil)
    }

    private func openPreferences() {
        WindowRouter.shared.openWindowAction?(id: "preferences")
    }

    private func open(_ urlString: String) {
        if let u = URL(string: urlString) { NSWorkspace.shared.open(u) }
    }
}
