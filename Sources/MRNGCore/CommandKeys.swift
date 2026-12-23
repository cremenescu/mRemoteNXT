// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

/// What a Command key does in a remote session. Each Command key has one owner.
public enum CommandKeyRole: String, CaseIterable, Identifiable, Sendable {
    /// Stays with the Mac: its chords go to the menus, and it types nothing in the session.
    case mac
    /// Stands in for Ctrl, in RDP and VNC.
    case ctrl
    /// The Windows key, in RDP; in VNC it acts as `mac`.
    case win

    public var id: String { rawValue }
}

/// The keyboard settings a session reads for every event, so a change applies at once.
public struct CommandKeySettings: Equatable, Sendable {
    public var left: CommandKeyRole
    public var right: CommandKeyRole
    /// Off: Option only types what the Mac layout puts on it, and Alt never goes out.
    public var optionSendsAlt: Bool
    /// Off: ⌘W from a Command key set to Ctrl reaches the session as Ctrl+W.
    public var commandWClosesTab: Bool
    /// Off: ⌘Q from a Command key set to Ctrl reaches the session as Alt+F4.
    public var commandQQuits: Bool
    /// The left Command key, set to Win, pressed and released on its own sends Win on its own.
    public var loneLeftCommandOpensStart: Bool
    /// A Command key set to Win acts as `mac` unless the session is in its own full screen.
    public var winOnlyInFullScreen: Bool

    public init(left: CommandKeyRole = .ctrl, right: CommandKeyRole = .ctrl,
                optionSendsAlt: Bool = true, commandWClosesTab: Bool = true,
                commandQQuits: Bool = true, loneLeftCommandOpensStart: Bool = false,
                winOnlyInFullScreen: Bool = false) {
        self.left = left
        self.right = right
        self.optionSendsAlt = optionSendsAlt
        self.commandWClosesTab = commandWClosesTab
        self.commandQQuits = commandQQuits
        self.loneLeftCommandOpensStart = loneLeftCommandOpensStart
        self.winOnlyInFullScreen = winOnlyInFullScreen
    }

    /// The settings as they apply to a session in or out of its own full screen.
    public func effective(inFullScreen: Bool) -> CommandKeySettings {
        guard winOnlyInFullScreen, !inFullScreen else { return self }
        var s = self
        if s.left == .win { s.left = .mac }
        if s.right == .win { s.right = .mac }
        return s
    }

    /// The roles saved for the two Command keys. Without them, the "Command acts as Ctrl"
    /// value that shipped before them: both, left or right.
    public static func roles(left: String?, right: String?,
                             commandAsCtrl: String?) -> (left: CommandKeyRole, right: CommandKeyRole) {
        if let l = left.flatMap(CommandKeyRole.init(rawValue:)),
           let r = right.flatMap(CommandKeyRole.init(rawValue:)) {
            return (l, r)
        }
        switch commandAsCtrl {
        case "left": return (.ctrl, .mac)
        case "right": return (.mac, .ctrl)
        default: return (.ctrl, .ctrl)
        }
    }

    func role(leftHeld: Bool, rightHeld: Bool, is role: CommandKeyRole) -> Bool {
        (leftHeld && left == role) || (rightHeld && right == role)
    }
}

/// The modifier keys the user holds on the Mac.
public struct HeldModifiers: Equatable, Sendable {
    public var control: Bool
    public var shift: Bool
    public var option: Bool
    public var leftCommand: Bool
    public var rightCommand: Bool

    public init(control: Bool = false, shift: Bool = false, option: Bool = false,
                leftCommand: Bool = false, rightCommand: Bool = false) {
        self.control = control
        self.shift = shift
        self.option = option
        self.leftCommand = leftCommand
        self.rightCommand = rightCommand
    }

    public var command: Bool { leftCommand || rightCommand }
}

/// The modifiers the server can hold down.
public enum RemoteModifier: CaseIterable, Sendable {
    case ctrl, shift, alt, win
}

/// One thing to send to the server.
public enum RemoteKeyEvent: Equatable, Sendable {
    case modifier(RemoteModifier, down: Bool)
    /// A set-1 scancode; `extended` is the E0 prefix.
    case scancode(UInt8, extended: Bool, down: Bool)
}

/// The system's counts of key presses and clicks, keys macOS takes for itself included.
/// A lone Command press moves none of them.
public struct InputCounts: Equatable, Sendable {
    public var keyDowns: UInt32
    public var leftClicks: UInt32
    public var rightClicks: UInt32
    public var otherClicks: UInt32

    public init(keyDowns: UInt32 = 0, leftClicks: UInt32 = 0, rightClicks: UInt32 = 0,
                otherClicks: UInt32 = 0) {
        self.keyDowns = keyDowns
        self.leftClicks = leftClicks
        self.rightClicks = rightClicks
        self.otherClicks = otherClicks
    }
}

/// What to do with a key equivalent (a chord with ⌘) before the menus see it.
public enum KeyEquivalentPlan: Equatable, Sendable {
    /// Leave it to the menus.
    case menu
    /// The session takes it: send these, then press and release the key.
    case key(before: [RemoteKeyEvent])
    /// The session takes it as these events, complete.
    case events([RemoteKeyEvent])
}

/// What a key that reached the view needs.
public struct KeyPlan: Equatable, Sendable {
    /// Modifier changes to send before the key.
    public var before: [RemoteKeyEvent]
    /// Ctrl or Win is held: the key must go as a scancode, since Windows reads a character
    /// as text and ignores the modifiers with it.
    public var shortcut: Bool
}

/// Brings the modifiers the server holds in line with the keys the user holds, for an RDP
/// session. No AppKit: the view turns each NSEvent into a call here and sends what comes
/// back.
///
/// Win is a modifier only: it goes down with the first key that reaches the session while
/// a Command key set to Win is held, and up when that key is let go or the session loses
/// the keyboard. A lone press sends Win on its own only for the left Command key, with
/// `loneLeftCommandOpensStart`, and only when nothing else happened during the press,
/// not even a shortcut macOS kept for itself.
public struct CommandKeyTracker: Sendable {
    public var settings: CommandKeySettings
    /// What the server holds down now.
    public private(set) var sent: Set<RemoteModifier> = []
    /// The system's counts when the left Command key was pressed on its own; nil = not armed.
    private var loneArm: InputCounts?

    /// HIToolbox's kVK_Command and kVK_RightCommand.
    public static let leftCommandKeyCode: UInt16 = 55
    public static let rightCommandKeyCode: UInt16 = 54

    /// Set-1 scancode of F4.
    static let f4: UInt8 = 0x3E

    public init(settings: CommandKeySettings = CommandKeySettings()) {
        self.settings = settings
    }

    /// Whether a lone press of the left Command key is waiting for its release.
    public var isArmed: Bool { loneArm != nil }

    /// A Command key set to Ctrl is held, or Ctrl itself.
    public func ctrlHeld(_ h: HeldModifiers) -> Bool {
        h.control || settings.role(leftHeld: h.leftCommand, rightHeld: h.rightCommand, is: .ctrl)
    }

    /// A Command key set to Win is held.
    public func winHeld(_ h: HeldModifiers) -> Bool {
        settings.role(leftHeld: h.leftCommand, rightHeld: h.rightCommand, is: .win)
    }

    /// Only Command keys that stay with the Mac are held: whatever reaches the view with
    /// them was not a menu shortcut, and typing the bare key would be wrong.
    public func belongsToMac(_ h: HeldModifiers) -> Bool {
        h.command && !settings.role(leftHeld: h.leftCommand, rightHeld: h.rightCommand, is: .ctrl)
            && !winHeld(h)
    }

    private var loneEnabled: Bool { settings.loneLeftCommandOpensStart && settings.left == .win }

    /// What the server should hold for `h`. Win is kept, never pressed, here: only a key
    /// presses it.
    private func wanted(_ h: HeldModifiers, composing: Bool = false) -> Set<RemoteModifier> {
        var w: Set<RemoteModifier> = []
        if ctrlHeld(h) { w.insert(.ctrl) }
        if h.shift { w.insert(.shift) }
        // A character Option composes goes as itself: Alt held with it would make it a
        // shortcut on the server.
        if h.option, settings.optionSendsAlt, !composing { w.insert(.alt) }
        if sent.contains(.win), winHeld(h) { w.insert(.win) }
        return w
    }

    private mutating func sync(to w: Set<RemoteModifier>) -> [RemoteKeyEvent] {
        var out: [RemoteKeyEvent] = []
        for m in RemoteModifier.allCases where sent.contains(m) && !w.contains(m) {
            out.append(.modifier(m, down: false))
            sent.remove(m)
        }
        for m in RemoteModifier.allCases where !sent.contains(m) && w.contains(m) {
            out.append(.modifier(m, down: true))
            sent.insert(m)
        }
        return out
    }

    /// A modifier key went down or up (flagsChanged). `keyCode` is the key that changed;
    /// `counts` are the system's counts now.
    public mutating func modifiersChanged(to h: HeldModifiers, keyCode: UInt16,
                                          counts: InputCounts) -> [RemoteKeyEvent] {
        var out = sync(to: wanted(h))
        let onlyLeftCommand = h == HeldModifiers(leftCommand: true)
        if let armed = loneArm {
            loneArm = nil
            // Only the release of that same key, with nothing else held and nothing pressed
            // or clicked in between, not even a key macOS kept (⌘Tab, ⌘Space, ⌘⇧4).
            if loneEnabled, keyCode == Self.leftCommandKeyCode, h == HeldModifiers(),
               armed == counts {
                out += [.modifier(.win, down: true), .modifier(.win, down: false)]
            }
        } else if loneEnabled, keyCode == Self.leftCommandKeyCode, onlyLeftCommand {
            loneArm = counts
        }
        return out
    }

    /// A key went down or up in the session. nil = the key stays with the Mac. `composing`
    /// is a character Option composes, which goes without Alt. With Ctrl or Win held the key
    /// goes by position, as a shortcut, so Alt stays: the Mac reports a composed character
    /// then too (the control character for ⌃⌥V, √ for ⌘⌥V), but Ctrl+Alt+V is what is meant.
    public mutating func key(down: Bool, held h: HeldModifiers, composing: Bool = false) -> KeyPlan? {
        loneArm = nil
        if belongsToMac(h) { return nil }
        var w = wanted(h, composing: composing && !ctrlHeld(h) && !winHeld(h))
        if down, winHeld(h) { w.insert(.win) }
        let before = sync(to: w)
        return KeyPlan(before: before, shortcut: ctrlHeld(h) || winHeld(h))
    }

    /// A mouse button went down in the session.
    public mutating func click(held h: HeldModifiers) -> [RemoteKeyEvent] {
        loneArm = nil
        return sync(to: wanted(h))
    }

    /// The session scrolled. The system counts no scrolls, so a lone press is off here.
    public mutating func scrolled() {
        loneArm = nil
    }

    /// A chord with ⌘, before the menus see it. `character` is the key's character without
    /// modifiers; `hasKey` whether the view can send that key by position.
    public mutating func keyEquivalent(character: String?, held h: HeldModifiers,
                                       connected: Bool, hasKey: Bool) -> KeyEquivalentPlan {
        loneArm = nil
        guard connected else { return .menu }
        // A Command key set to Win owns every chord, so a menu item can't take Win+R,
        // Win+E or Win+X away from Windows. ⌃⌘F alone stays with the app: it is how a
        // session leaves its own full screen, where a Win key is most likely in use.
        if winHeld(h) {
            guard hasKey, !Self.isFullScreenChord(character, h) else { return .menu }
            var w = wanted(h)
            w.insert(.win)
            return .key(before: sync(to: w))
        }
        let ctrlCommand = settings.role(leftHeld: h.leftCommand, rightHeld: h.rightCommand, is: .ctrl)
        guard ctrlCommand, !h.control, !h.shift, !h.option else { return .menu }
        switch character?.lowercased() {
        case "q" where !settings.commandQQuits:
            var w = wanted(h)
            w.remove(.ctrl)
            w.insert(.alt)
            var out = sync(to: w)
            out += [.scancode(Self.f4, extended: false, down: true),
                    .scancode(Self.f4, extended: false, down: false)]
            // Ctrl again for the Command key still held, so the next key is Ctrl+key.
            out += sync(to: wanted(h))
            return .events(out)
        case "w" where !settings.commandWClosesTab && hasKey:
            return .key(before: sync(to: wanted(h)))
        default:
            return .menu
        }
    }

    /// ⌃⌘F, the app's Full Screen, with no Shift or Option.
    private static func isFullScreenChord(_ character: String?, _ h: HeldModifiers) -> Bool {
        character?.lowercased() == "f" && h.control && !h.shift && !h.option
    }

    /// Lets go of a modifier the view is about to send a key without, such as Alt before a
    /// character typed with AltGr. The next key or modifier change brings it back if held.
    public mutating func letGo(_ m: RemoteModifier) -> [RemoteKeyEvent] {
        guard sent.contains(m) else { return [] }
        sent.remove(m)
        return [.modifier(m, down: false)]
    }

    /// The session lost the keyboard (another window, another app, another responder):
    /// nothing stays held on the server, and a lone press is off.
    public mutating func releaseAll() -> [RemoteKeyEvent] {
        loneArm = nil
        return sync(to: [])
    }
}
