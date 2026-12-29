// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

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
