// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit

/// The text field a window is editing, and ending that edit from a click elsewhere.
enum TextEditing {
    /// The field being edited. AppKit edits a text field through the window's field editor,
    /// which is then the first responder and has the field as its delegate.
    static func field(in window: NSWindow) -> NSView? {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return (editor.delegate as? NSView) ?? editor
    }

    /// Ends the edit for a mouse down, unless it went down on the field itself, where it
    /// places the caret or selects. The click goes on afterwards and does what it always did.
    static func end(in window: NSWindow, for event: NSEvent) {
        guard let field = field(in: window),
              !field.convert(field.bounds, to: nil).contains(event.locationInWindow) else { return }
        window.makeFirstResponder(nil)
    }
}

/// Behind an area of the window: a mouse down inside it ends the edit of the text field that
/// has the keyboard, as a click on an AppKit list does. For an area whose SwiftUI content
/// takes its clicks without becoming first responder, as the rows of the tree do with their
/// tap gesture: a click on one left the caret in the search, in Quick Connect or in a field
/// of the panel under the tree.
struct EndsTextEditingOnClick: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Area() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Area: NSView {
        private var monitor: Any?

        /// Out of the way of the clicks it watches: they reach the content in front.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                self?.mouseWentDown(event)
                return event
            }
        }

        private func mouseWentDown(_ event: NSEvent) {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            TextEditing.end(in: window, for: event)
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
