// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit

/// Where a window first meets its model: the only place in the SwiftUI tree that can see
/// the NSWindow, so it registers the pair with WindowRegistry. What SwiftUI has no word for is
/// told to the window here too: its toolbar, how big it is the first time, and that something is
/// not saved yet, which macOS shows as a dot in the red button.
///
/// The title bar itself is set with navigationTitle/Subtitle/Document in ContentView.
/// Writing it onto the NSWindow from here as well raced with SwiftUI and lost.
struct WindowChrome: NSViewRepresentable {
    let fileURL: URL?
    let isEdited: Bool
    let model: AppModel

    func makeCoordinator() -> MainToolbar { MainToolbar(model) }

    func makeNSView(context: Context) -> NSView {
        let v = ArrivalView(frame: .zero)
        // At once, so that the window is never seen without its toolbar.
        v.onArrival = { [toolbar = context.coordinator] window in
            toolbar.install(in: window)
            Self.setFirstSize(of: window)
        }
        DispatchQueue.main.async { apply(from: v) }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(from: nsView) }
    }

    /// The size of a new window: wide enough for the whole toolbar, or as much of that as the
    /// screen has room for. The window is not placed yet: SwiftUI centres it next, or gives it the
    /// size and the place that macOS remembers. The scene's defaultSize would show the window
    /// first and fill it after, with its toolbar arriving in plain sight.
    private static func setFirstSize(of window: NSWindow) {
        guard !window.isVisible, window.frameAutosaveName.isEmpty,
              let room = (NSScreen.main ?? window.screen)?.visibleFrame.size else { return }
        // Never below what it has now, the least its content needs.
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.minY,
                               width: max(window.frame.width, min(1440, room.width)),
                               height: max(window.frame.height, min(900, room.height))),
                        display: false)
    }

    private func apply(from view: NSView) {
        guard let window = view.window else { return }
        WindowRegistry.shared.attach(model: model, to: window)
        window.isDocumentEdited = isEdited
    }

    private final class ArrivalView: NSView {
        var onArrival: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onArrival?(window) }
        }
    }
}

/// Confirms Cmd+Q while connections are open or edits are unsaved, anywhere in the app.
///
/// Quitting used to be instant, which is unforgiving next to Cmd+W on a keyboard where the
/// two keys are neighbours: one slip and every session is gone. (Cmd+W now closes a tab;
/// the per-window equivalent of this guard is WindowCloseGuard.)
final class QuitGuardDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftUI builds the main menu after launch, so the Cmd+W fixup has to wait for it.
        // (Reopening last session's windows is driven from the first window's onAppear,
        // where the open-window action is available.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainMenuFixup.apply()
        }
        // After the windows have had their moment: a panel that lands on top of a tree
        // still drawing itself reads as something gone wrong rather than as news.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            WhatsNewWindow.showAfterUpdateIfNeeded()
        }
        MainActor.assumeIsolated {
            SettingsFileStore.shared.start()
            TextEditing.refuseLongPastes()
        }
    }

    /// The settings file, if one is kept, gets what changed since its last write.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { SettingsFileStore.shared.writeIfChanged() }
        // AppKit leaves with exit(), and there FreeRDP and OpenSSL take their own things down,
        // the log among them, with the threads of the open sessions still at work: a session
        // that was reconnecting just then ended the quit in a crash report. What is added last
        // runs first, once AppKit is done, and nothing of the kind comes after it.
        atexit {
            fflush(nil)
            _exit(0)
        }
    }

    /// Keep the app alive with no windows open, like Finder or Mail: the menu bar stays,
    /// and Cmd+N or the Dock icon brings a window back. Closing the last window is not a
    /// decision to quit — especially now that closing one is a routine thing to do.
    /// .rdp files from the Finder and rdp:// links. SwiftUI may deliver the same open to
    /// onOpenURL as well; RDPLaunch drops the repeat.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { RDPLaunch.open(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { confirmQuit() }
    }

    @MainActor
    private func confirmQuit() -> NSApplication.TerminateReply {
        let registry = WindowRegistry.shared
        let (sessions, dirty) = registry.totals
        guard sessions > 0 || dirty else {
            registry.beginTermination()
            return terminateOnceLogIsCompressed()
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("Quit.Title")
        alert.informativeText = {
            if sessions > 0 && dirty {
                return String(format: t("Quit.BodyBoth"), sessions)
            } else if sessions > 0 {
                return String(format: t("Quit.BodySessions"), sessions)
            }
            return t("Quit.BodyUnsaved")
        }()
        alert.addButton(withTitle: t("Quit.Confirm"))   // first = default
        alert.addCancelButton(withTitle: t("Delete.Cancel"))
        if dirty { alert.addButton(withTitle: t("Quit.SaveAndQuit")) }

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            registry.beginTermination()
            return terminateOnceLogIsCompressed()
        case .alertThirdButtonReturn where dirty:
            registry.saveAllDirty()
            registry.beginTermination()
            return terminateOnceLogIsCompressed()
        default:
            return .terminateCancel
        }
    }

    /// A rotated RDP diagnostic log is gzipped in the background, a fifth of a second for
    /// 50 MB. Quitting in the middle would leave it plain until the next launch, so the app
    /// hides at once and quits when the compression is done. A log from before rotation
    /// existed (gigabytes) can take longer: after five seconds the app quits anyway, and that
    /// file is compressed again at the next launch.
    @MainActor
    private func terminateOnceLogIsCompressed() -> NSApplication.TerminateReply {
        guard RDPClient.diagnosticLogBusy() else { return .terminateNow }
        NSApp.hide(nil)
        RDPClient.whenDiagnosticLogIdle(within: 5) {
            MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
}
