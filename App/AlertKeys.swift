// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit

/// Which keys answer a question, set here because AppKit goes by the words: Escape is only for a
/// button called "Cancel", in English or in the language of the Mac. In Romanian, or with the app
/// in another language than the Mac, Escape did nothing.
extension NSAlert {
    /// The button that changes nothing, after the first one, which is Return's: Escape presses it.
    func addCancelButton(withTitle title: String) {
        addButton(withTitle: title).keyEquivalent = "\u{1b}"
    }

    /// Where Return may not go on either: it and Escape both press the first button, which is the
    /// one that changes nothing. AppKit gives it one of the two, the words deciding which.
    func cancelWithFirstButton() {
        buttons[0].keyEquivalent = "\r"
        let escape = NSButton(title: "", target: buttons[0], action: #selector(NSButton.performClick(_:)))
        escape.keyEquivalent = "\u{1b}"
        escape.frame = .zero
        escape.refusesFirstResponder = true
        escape.setAccessibilityElement(false)
        window.contentView?.addSubview(escape)
    }
}
