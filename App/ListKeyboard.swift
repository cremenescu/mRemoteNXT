// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import SwiftUI

/// Who has the keyboard in a window: the session on screen, the list of connections or a
/// text field.
///
/// The session asks for it every time it is drawn, which is how it gets it back after a search,
/// a sheet or a closed tab. It is refused while a text field is typed in, and while the list has
/// the keyboard: from a click in the list until a tab is picked or a session is clicked.
/// A tab that is no longer in front gives it up.
@MainActor
enum WindowKeyboard {
    /// The list is the table on the first side of the split view.
    static func isInList(of window: NSWindow) -> Bool {
        guard let table = window.firstResponder as? NSTableView,
              let side = sequence(first: table as NSView, next: \.superview)
                .first(where: { $0.superview is NSSplitView }) else { return false }
        return (side.superview as? NSSplitView)?.arrangedSubviews.first === side
    }

    /// For the session on screen, whenever it is drawn.
    static func offer(to view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window, window.firstResponder !== view,
                  !(window.firstResponder is NSText), !isInList(of: window) else { return }
            window.makeFirstResponder(view)
        }
    }

    /// For a tab behind another one, whenever it is drawn. Not every tab has a view that takes
    /// the keyboard: one still reading its logon has none, nor has one that could not be opened.
    /// Behind such a tab the session went on hearing what was typed, passwords included.
    static func takeBack(from tab: NSView) {
        DispatchQueue.main.async {
            guard let window = tab.window, let holder = window.firstResponder as? NSView,
                  holder.isDescendant(of: tab) else { return }
            window.makeFirstResponder(nil)
        }
    }

    /// From the list to a session: its tab was picked or opened, or a key was sent to it.
    static func passFromList(to session: UUID?, in window: NSWindow?) {
        guard let window, isInList(of: window) else { return }
        give(to: session, in: window)
    }

    /// A session whose view is still to be made takes the keyboard once it is.
    static func give(to session: UUID?, in window: NSWindow) {
        let view = session.flatMap { SessionViews.shared.view(for: $0) } as? NSView
        window.makeFirstResponder(view?.window === window ? view : nil)
    }
}

/// Behind the list of connections: gives it the keyboard on a click, and hears Return there.
///
/// The rows take their clicks with a tap gesture, which leaves the keyboard where it was: in the
/// search, in a field of the panel, or in the session, where Return went when it was meant for
/// the connection just clicked. A click in an AppKit list gives the list the keyboard, and so
/// does one here.
struct ListKeyboard: NSViewRepresentable {
    /// The one whose tab is in front.
    let session: UUID?
    let onReturn: () -> Void

    func makeNSView(context: Context) -> Area {
        let area = Area()
        updateNSView(area, context: context)
        return area
    }

    func updateNSView(_ area: Area, context: Context) {
        area.session = session
        area.onReturn = onReturn
    }

    final class Area: NSView {
        var session: UUID?
        var onReturn: () -> Void = {}
        private var monitors: [Any] = []
        /// The Return that opened the editor is still down.
        private var isHeld = false

        /// Out of the way of the clicks it watches: they reach the content in front.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitors()
            guard window != nil else { return }
            monitors = [
                NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
                ) { [weak self] event in
                    self?.mouseWentDown(event)
                    return event
                },
                NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self else { return event }
                    // Held down, it would press the default button of the editor as it opens.
                    if event.isARepeat { return isHeld ? nil : event }
                    isHeld = takes(event)
                    if isHeld { onReturn() }
                    return isHeld ? nil : event
                }
            ].compactMap { $0 }
        }

        /// The list was put away with the keyboard in it. AppKit passes that on to the next
        /// field, Quick Connect, right after this: the session gets it instead.
        override func viewDidHide() {
            super.viewDidHide()
            guard let window, WindowKeyboard.isInList(of: window) else { return }
            DispatchQueue.main.async { [weak self] in WindowKeyboard.give(to: self?.session, in: window) }
        }

        private func mouseWentDown(_ event: NSEvent) {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            TextEditing.end(in: window, for: event)
            if event.type == .leftMouseDown, let table = clickedTable(event) {
                window.makeFirstResponder(table)
            }
        }

        /// The list, when the click is one it gets: the search stands over it, and a click on a
        /// window behind another one may only bring it to the front.
        private func clickedTable(_ event: NSEvent) -> NSTableView? {
            guard let window,
                  let clicked = window.contentView?.superview?.hitTest(event.locationInWindow),
                  window.isKeyWindow || clicked.acceptsFirstMouse(for: event) else { return nil }
            return sequence(first: clicked, next: \.superview).lazy.compactMap { $0 as? NSTableView }.first
        }

        /// Return, or Enter on the number pad, while the list has the keyboard, or nothing has it
        /// and no tab is open.
        private func takes(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil,
                  !isHiddenOrHasHiddenAncestor,
                  ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers),
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            else { return false }
            let isFree = window.firstResponder == nil || window.firstResponder === window
            return isFree ? session == nil : WindowKeyboard.isInList(of: window)
        }

        private func removeMonitors() {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
        }

        deinit { removeMonitors() }
    }
}
