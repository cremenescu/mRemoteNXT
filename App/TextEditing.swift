// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit

/// The text field a window is editing: ending that edit from a click elsewhere, and keeping out
/// of it a text no field can take.
enum TextEditing {
    /// More than any address, password or command there is, in UTF-16 units.
    static let longest = 10_000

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

    /// A text that long gets into a field only by mistake, a log still on the clipboard, and AppKit
    /// pays for it out of all proportion: 40,000 characters in a password field took more than 2 GB
    /// of memory, four times as much for twice the text, and a tool's command of as many lines as a
    /// crash report held the app for seconds at every key. Such a paste is refused, with a beep.
    ///
    /// Cmd+V, Edit > Paste and both pastes of the field's own menu are menu items, and this notice
    /// comes right before what they do.
    @MainActor static func refuseLongPastes() {
        NotificationCenter.default.addObserver(
            forName: NSMenu.willSendActionNotification, object: nil, queue: nil
        ) { notice in
            let action = (notice.userInfo?["MenuItem"] as? NSMenuItem)?.action
            guard action == #selector(NSText.paste(_:)) || action == #selector(NSTextView.pasteAsPlainText(_:))
            else { return }
            MainActor.assumeIsolated {
                guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                      editor.isFieldEditor, editor.isEditable,
                      let text = NSPasteboard.general.string(forType: .string), text.utf16.count > longest
                else { return }
                editor.isEditable = false
                NSSound.beep()
                DispatchQueue.main.async { editor.isEditable = true }
            }
        }
    }
}
