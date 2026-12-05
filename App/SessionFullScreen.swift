// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import SwiftUI

/// A tab's hold on its session's view, as SessionFullScreen sees it: lent to a window of
/// its own and taken back, with the connection left running.
@MainActor
protocol SessionViewLending: AnyObject {
    /// True while the view is out in another window.
    var isLent: Bool { get }
    /// Whether the tab is the one on screen in its window.
    var isActive: Bool { get }
    /// Takes the view out of the tab; nil when it is out already.
    func lend() -> NSView?
    /// Puts the view back in the tab, at the tab's size.
    func takeBack()
}

/// A session view that hears the mouse and sets the cursor only while it is on screen.
@MainActor
protocol ActiveTabTracking: AnyObject {
    var isActiveTab: Bool { get set }
}

extension SessionHostView: SessionViewLending {}
extension RDPNSView: ActiveTabTracking {}
extension VNCNSView: ActiveTabTracking {}

/// One session in full screen, in a Space of its own.
///
/// The window's own full screen (the green button, ⌃⌘F) takes the whole window, every tab
/// with it. This takes one session: its view moves out of the tab into a window that goes
/// full screen, the window it came from stays as it was with its other tabs, and the view
/// moves back into its tab when that window leaves full screen. The view is moved, never
/// made again, so the connection carries on through both moves.
@MainActor
final class SessionFullScreen: NSObject, NSWindowDelegate {
    private final class WeakHost {
        weak var host: SessionViewLending?
        init(_ host: SessionViewLending) { self.host = host }
    }

    private final class WeakModel {
        weak var model: AppModel?
        init(_ model: AppModel) { self.model = model }
    }

    /// Session id -> its tab's hold on the view. Weak: a tab that closes drops out by itself.
    private static var hosts: [UUID: WeakHost] = [:]
    /// The sessions out in full screen now.
    private static var out: [UUID: SessionFullScreen] = [:]
    /// Sessions to take out as soon as their tab has a view: one still waiting for its logon
    /// from 1Password, or a tab SwiftUI has not made yet.
    private static var wanted: [UUID: WeakModel] = [:]

    /// Called by a session's container when it makes the tab's view.
    static func register(_ host: SessionViewLending, for id: UUID) {
        hosts = hosts.filter { $0.value.host != nil }
        hosts[id] = WeakHost(host)
        guard let model = wanted.removeValue(forKey: id)?.model else { return }
        // Not from inside SwiftUI's update, which is where the view is being made.
        DispatchQueue.main.async { enter(id, model: model) }
    }

    static func isOut(_ id: UUID) -> Bool { out[id] != nil }

    /// Takes the session to full screen: now if its tab has a view, else as soon as it has.
    static func request(_ id: UUID, model: AppModel) {
        guard out[id] == nil else { return }
        if hosts[id]?.host != nil {
            enter(id, model: model)
        } else {
            wanted[id] = WeakModel(model)
        }
    }

    /// Brings the session back to its tab: out of full screen first, and the view follows.
    static func leave(_ id: UUID) {
        wanted[id] = nil
        out[id]?.leave()
    }

    /// Called whenever a window's sessions change. A session whose tab is gone (closed, or
    /// replaced by a reconnect) takes its full-screen window with it.
    static func sessionsChanged(in model: AppModel) {
        let alive = Set(model.sessions.map(\.id))
        for (id, entry) in out where entry.model === model && !alive.contains(id) {
            entry.finish(closingWindow: true)
        }
        wanted = wanted.filter { id, ref in
            guard let owner = ref.model else { return false }
            return owner !== model || alive.contains(id)
        }
    }

    private static func enter(_ id: UUID, model: AppModel, attempt: Int = 0) {
        guard out[id] == nil,
              let session = model.sessions.first(where: { $0.id == id }),
              let host = hosts[id]?.host, !host.isLent else { return }
        // A window restoring its tabs at launch may not be on screen yet. Full screen waits
        // for it, so that closing that window later still takes this one along.
        guard let owner = WindowRegistry.shared.window(for: model) else {
            if attempt < 25 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    enter(id, model: model, attempt: attempt + 1)
                }
            }
            return
        }
        guard let view = host.lend() else { return }
        let entry = SessionFullScreen(sessionID: id, title: session.title, model: model,
                                      host: host, view: view, owner: owner)
        out[id] = entry
        model.fullScreenSessionIDs.insert(id)
        entry.show()
    }

    // MARK: - One session's window

    private let sessionID: UUID
    private weak var model: AppModel?
    private weak var host: SessionViewLending?
    private weak var owner: NSWindow?
    private let view: NSView
    private let window: NSWindow
    private var ownerObserver: NSObjectProtocol?
    private var done = false

    private init(sessionID: UUID, title: String, model: AppModel, host: SessionViewLending,
                 view: NSView, owner: NSWindow) {
        self.sessionID = sessionID
        self.model = model
        self.host = host
        self.owner = owner
        self.view = view
        // Over the window it came from: full screen then happens on that display, and the
        // way back shrinks onto it.
        let frame = owner.frame
        window = NSWindow(contentRect: frame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        // A window of its own, even when System Settings prefers tabs always.
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = .black
        window.setFrame(frame, display: false)
        let content = NSView()
        window.contentView = content
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        window.initialFirstResponder = view
        window.delegate = self
        // On screen here, whichever tab is picked in the window it came from.
        (view as? ActiveTabTracking)?.isActiveTab = true
        // Closing the window it came from ends the session, and this window goes with it.
        ownerObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: owner, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(closingWindow: true) }
        }
    }

    private func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        window.toggleFullScreen(nil)
    }

    private func leave() {
        if window.styleMask.contains(.fullScreen) {
            // windowDidExitFullScreen brings the view back once the animation is over.
            window.toggleFullScreen(nil)
        } else {
            bringBack(closingWindow: true)
        }
    }

    /// The view goes back into its tab, the tab comes forward and this window goes.
    private func bringBack(closingWindow: Bool) {
        guard !done else { return }
        if let host, host.isLent {
            host.takeBack()
            (view as? ActiveTabTracking)?.isActiveTab = host.isActive
        }
        let model = model, owner = owner, id = sessionID
        finish(closingWindow: closingWindow)
        model?.showSession(id)
        owner?.makeKeyAndOrderFront(nil)
    }

    /// Done with the window. Nothing is given back here: a tab that still has its session
    /// got the view back in bringBack, and a tab that is gone has nothing to take it.
    private func finish(closingWindow: Bool) {
        guard !done else { return }
        done = true
        let keep = Self.out.removeValue(forKey: sessionID)
        model?.fullScreenSessionIDs.remove(sessionID)
        if let ownerObserver { NotificationCenter.default.removeObserver(ownerObserver) }
        ownerObserver = nil
        FullScreenMenuBar.shared.didExit(window)
        window.delegate = nil
        if closingWindow { window.close() }
        // Kept until AppKit is done with the window, which may be what called us.
        DispatchQueue.main.async { _ = keep }
    }

    // MARK: NSWindowDelegate

    /// The menu bar behaves as Settings says for any window in full screen.
    func window(_ window: NSWindow,
                willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = [])
        -> NSApplication.PresentationOptions {
        FullScreenMenuBar.shared.options(proposed: proposedOptions)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        FullScreenMenuBar.shared.didEnter(window)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        FullScreenMenuBar.shared.didExit(window)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        bringBack(closingWindow: true)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        bringBack(closingWindow: true)
    }

    /// Closed from its title bar: the session goes back to its tab rather than ending.
    func windowWillClose(_ notification: Notification) {
        bringBack(closingWindow: false)
    }
}

/// What a tab shows while its session is out in full screen.
struct SessionAwayView: View {
    let sessionID: UUID

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(t("FullScreen.Away"))
                .font(.headline)
            Text(t("FullScreen.AwayNote"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Button(t("FullScreen.BringBack")) { SessionFullScreen.leave(sessionID) }
                .padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
