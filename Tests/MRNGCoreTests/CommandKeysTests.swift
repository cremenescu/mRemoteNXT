// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
@testable import MRNGCore

final class CommandKeysTests: XCTestCase {
    private let leftCmd = CommandKeyTracker.leftCommandKeyCode
    private let rightCmd = CommandKeyTracker.rightCommandKeyCode
    private let shiftKey: UInt16 = 56
    private let none = HeldModifiers()
    private let left = HeldModifiers(leftCommand: true)
    private let right = HeldModifiers(rightCommand: true)

    private func down(_ m: RemoteModifier) -> RemoteKeyEvent { .modifier(m, down: true) }
    private func up(_ m: RemoteModifier) -> RemoteKeyEvent { .modifier(m, down: false) }
    private let f4Down = RemoteKeyEvent.scancode(0x3E, extended: false, down: true)
    private let f4Up = RemoteKeyEvent.scancode(0x3E, extended: false, down: false)

    private func tracker(_ l: CommandKeyRole, _ r: CommandKeyRole,
                         configure: (inout CommandKeySettings) -> Void = { _ in }) -> CommandKeyTracker {
        var s = CommandKeySettings(left: l, right: r)
        configure(&s)
        return CommandKeyTracker(settings: s)
    }

    // MARK: - Settings

    func testRolesFromTheSettingThatShipped() {
        XCTAssertTrue(CommandKeySettings.roles(left: nil, right: nil, commandAsCtrl: nil) == (.ctrl, .ctrl))
        XCTAssertTrue(CommandKeySettings.roles(left: nil, right: nil, commandAsCtrl: "both") == (.ctrl, .ctrl))
        XCTAssertTrue(CommandKeySettings.roles(left: nil, right: nil, commandAsCtrl: "left") == (.ctrl, .mac))
        XCTAssertTrue(CommandKeySettings.roles(left: nil, right: nil, commandAsCtrl: "right") == (.mac, .ctrl))
        XCTAssertTrue(CommandKeySettings.roles(left: "mac", right: "win", commandAsCtrl: "left") == (.mac, .win))
        // One of the two unreadable: the old setting still decides.
        XCTAssertTrue(CommandKeySettings.roles(left: "win", right: "x", commandAsCtrl: "right") == (.mac, .ctrl))
    }

    func testWinOnlyInFullScreen() {
        let s = CommandKeySettings(left: .win, right: .ctrl, winOnlyInFullScreen: true)
        XCTAssertEqual(s.effective(inFullScreen: true).left, .win)
        XCTAssertEqual(s.effective(inFullScreen: false).left, .mac)
        XCTAssertEqual(s.effective(inFullScreen: false).right, .ctrl)
        let always = CommandKeySettings(left: .win, right: .win)
        XCTAssertEqual(always.effective(inFullScreen: false), always)
    }

    // MARK: - Ctrl

    func testCommandAsCtrlFollowsTheKeys() {
        var k = tracker(.ctrl, .mac)
        XCTAssertEqual(k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init()), [down(.ctrl)])
        XCTAssertEqual(k.key(down: true, held: left), KeyPlan(before: [], shortcut: true))
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [up(.ctrl)])
        // The right key stays with the Mac.
        XCTAssertEqual(k.modifiersChanged(to: right, keyCode: rightCmd, counts: .init()), [])
        XCTAssertNil(k.key(down: true, held: right))
    }

    func testOptionComposingGoesWithoutAlt() {
        var k = tracker(.ctrl, .ctrl)
        let option = HeldModifiers(option: true)
        XCTAssertEqual(k.modifiersChanged(to: option, keyCode: 58, counts: .init()), [down(.alt)])
        XCTAssertEqual(k.key(down: true, held: option, composing: true)?.before, [up(.alt)])
        XCTAssertEqual(k.key(down: false, held: option, composing: true)?.before, [])
        // Option+arrow is Alt+arrow again.
        XCTAssertEqual(k.key(down: true, held: option)?.before, [down(.alt)])
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: 58, counts: .init()), [up(.alt)])
    }

    func testControlOptionLetterKeepsAlt() {
        // With Control held the Mac reports a composed character for every letter (U+0016
        // for ⌃⌥V), and from a Command key set to Ctrl the Option one (√ for ⌘⌥V). Both are
        // shortcuts and go by position, so Ctrl+Alt+V has to arrive whole.
        for (held, keyCode) in [(HeldModifiers(control: true, option: true), UInt16(59)),
                                 (HeldModifiers(option: true, leftCommand: true), leftCmd)] {
            var k = tracker(.ctrl, .ctrl)
            _ = k.modifiersChanged(to: HeldModifiers(option: true), keyCode: 58, counts: .init())
            _ = k.modifiersChanged(to: held, keyCode: keyCode, counts: .init())
            XCTAssertEqual(k.sent, [.ctrl, .alt])
            let plan = k.key(down: true, held: held, composing: true)
            XCTAssertEqual(plan?.before, [])
            XCTAssertEqual(plan?.shortcut, true)
            XCTAssertEqual(k.sent, [.ctrl, .alt])
        }
    }

    // MARK: - ⌘Q and ⌘W

    func testCommandQAsAltF4ThenCtrlAgain() {
        // Review case: Command set to Ctrl held, ⌘Q set to Alt+F4: Q and then L give
        // Alt+F4 and then Ctrl+L.
        var k = tracker(.ctrl, .ctrl) { $0.commandQQuits = false }
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.keyEquivalent(character: "q", held: left, connected: true, hasKey: true),
                       .events([up(.ctrl), down(.alt), f4Down, f4Up, up(.alt), down(.ctrl)]))
        XCTAssertEqual(k.sent, [.ctrl])
        XCTAssertEqual(k.key(down: true, held: left), KeyPlan(before: [], shortcut: true))
    }

    func testCommandQAndWStayWithTheMenusByDefault() {
        var k = tracker(.ctrl, .ctrl)
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.keyEquivalent(character: "q", held: left, connected: true, hasKey: true), .menu)
        XCTAssertEqual(k.keyEquivalent(character: "w", held: left, connected: true, hasKey: true), .menu)
    }

    func testCommandWAsCtrlW() {
        var k = tracker(.ctrl, .ctrl) { $0.commandWClosesTab = false }
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.keyEquivalent(character: "w", held: left, connected: true, hasKey: true),
                       .key(before: []))
    }

    func testCommandQAndWOnlyWhileConnected() {
        var k = tracker(.ctrl, .ctrl) { $0.commandQQuits = false; $0.commandWClosesTab = false }
        XCTAssertEqual(k.keyEquivalent(character: "q", held: left, connected: false, hasKey: true), .menu)
        XCTAssertEqual(k.keyEquivalent(character: "w", held: left, connected: false, hasKey: true), .menu)
    }

    func testCommandQChoiceIsOnlyForACtrlCommandKey() {
        // Mac: the menus. Win: Win+Q like any other chord.
        var k = tracker(.mac, .win) { $0.commandQQuits = false }
        XCTAssertEqual(k.keyEquivalent(character: "q", held: left, connected: true, hasKey: true), .menu)
        XCTAssertEqual(k.keyEquivalent(character: "q", held: right, connected: true, hasKey: true),
                       .key(before: [down(.win)]))
    }

    // MARK: - Win

    func testWinGoesDownWithTheFirstKeyAndUpWithItsCommandKey() {
        var k = tracker(.mac, .win)
        // Nothing for the press itself.
        XCTAssertEqual(k.modifiersChanged(to: right, keyCode: rightCmd, counts: .init()), [])
        XCTAssertEqual(k.keyEquivalent(character: "r", held: right, connected: true, hasKey: true),
                       .key(before: [down(.win)]))
        XCTAssertEqual(k.keyEquivalent(character: "e", held: right, connected: true, hasKey: true),
                       .key(before: []))
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: rightCmd, counts: .init()), [up(.win)])
        XCTAssertEqual(k.sent, [])
    }

    func testWinCommandClaimsEveryChordWithModifiers() {
        var k = tracker(.win, .win)
        let shifted = HeldModifiers(shift: true, leftCommand: true)
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.modifiersChanged(to: shifted, keyCode: shiftKey, counts: .init()), [down(.shift)])
        XCTAssertEqual(k.keyEquivalent(character: "s", held: shifted, connected: true, hasKey: true),
                       .key(before: [down(.win)]))
    }

    func testControlCommandFStaysWithTheAppFromAWinKey() {
        // ⌃⌘F is how a session leaves its own full screen, where a Win key is most in use.
        var k = tracker(.win, .win)
        let controlLeft = HeldModifiers(control: true, leftCommand: true)
        XCTAssertEqual(k.keyEquivalent(character: "f", held: controlLeft, connected: true, hasKey: true), .menu)
        // Not with Shift, and not ⌘F on its own.
        let shifted = HeldModifiers(control: true, shift: true, leftCommand: true)
        XCTAssertNotEqual(k.keyEquivalent(character: "f", held: shifted, connected: true, hasKey: true), .menu)
        XCTAssertNotEqual(k.keyEquivalent(character: "f", held: left, connected: true, hasKey: true), .menu)
    }

    func testWinChordNotClaimedWithoutAKeyOrASession() {
        var k = tracker(.win, .win)
        XCTAssertEqual(k.keyEquivalent(character: "r", held: left, connected: false, hasKey: true), .menu)
        XCTAssertEqual(k.keyEquivalent(character: nil, held: left, connected: true, hasKey: false), .menu)
        XCTAssertEqual(k.sent, [])
    }

    func testCtrlAndWinTogether() {
        var k = tracker(.ctrl, .win)
        let both = HeldModifiers(leftCommand: true, rightCommand: true)
        XCTAssertEqual(k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init()), [down(.ctrl)])
        XCTAssertEqual(k.modifiersChanged(to: both, keyCode: rightCmd, counts: .init()), [])
        XCTAssertEqual(k.keyEquivalent(character: "d", held: both, connected: true, hasKey: true),
                       .key(before: [down(.win)]))
        XCTAssertEqual(k.modifiersChanged(to: left, keyCode: rightCmd, counts: .init()), [up(.win)])
    }

    func testWinIsNotPressedByAClick() {
        var k = tracker(.win, .mac)
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.click(held: left), [])
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [])
    }

    func testWinCommandAsMacOutsideFullScreen() {
        var k = tracker(.win, .ctrl) { $0.winOnlyInFullScreen = true }
        k.settings = k.settings.effective(inFullScreen: false)
        XCTAssertEqual(k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init()), [])
        XCTAssertEqual(k.keyEquivalent(character: "r", held: left, connected: true, hasKey: true), .menu)
        XCTAssertNil(k.key(down: true, held: left))
    }

    // MARK: - Lone Win

    private func loneTracker() -> CommandKeyTracker {
        tracker(.win, .ctrl) { $0.loneLeftCommandOpensStart = true }
    }

    func testLoneLeftCommandSendsWin() {
        var k = loneTracker()
        let c = InputCounts(keyDowns: 10)
        XCTAssertEqual(k.modifiersChanged(to: left, keyCode: leftCmd, counts: c), [])
        XCTAssertTrue(k.isArmed)
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: c), [down(.win), up(.win)])
        XCTAssertFalse(k.isArmed)
        XCTAssertEqual(k.sent, [])
    }

    func testLoneWinIsOffByDefaultAndOnlyOnTheLeftWinKey() {
        var off = tracker(.win, .win)
        _ = off.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(off.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [])

        var rightKey = tracker(.ctrl, .win) { $0.loneLeftCommandOpensStart = true }
        _ = rightKey.modifiersChanged(to: right, keyCode: rightCmd, counts: .init())
        XCTAssertEqual(rightKey.modifiersChanged(to: none, keyCode: rightCmd, counts: .init()), [])

        var leftCtrl = tracker(.ctrl, .win) { $0.loneLeftCommandOpensStart = true }
        _ = leftCtrl.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(leftCtrl.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [up(.ctrl)])
    }

    func testNoLoneWinAfterAKeyMacOSKept() {
        // ⌘Tab, ⌘Space, ⌘⇧4: the view never sees the key, the system's count moves.
        var k = loneTracker()
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: InputCounts(keyDowns: 10))
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: InputCounts(keyDowns: 11)), [])
    }

    func testNoLoneWinAfterAClickAnywhere() {
        var k = loneTracker()
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: InputCounts(leftClicks: 3))
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: InputCounts(leftClicks: 4)), [])

        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.click(held: left), [])
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [])
    }

    func testNoLoneWinAfterAScroll() {
        // The system counts no scrolls, so the view says when one happened.
        var k = loneTracker()
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        k.scrolled()
        XCTAssertFalse(k.isArmed)
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [])
    }

    func testNoLoneWinAfterAnotherModifier() {
        var k = loneTracker()
        let shifted = HeldModifiers(shift: true, leftCommand: true)
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.modifiersChanged(to: shifted, keyCode: shiftKey, counts: .init()), [down(.shift)])
        XCTAssertEqual(k.modifiersChanged(to: HeldModifiers(shift: true), keyCode: leftCmd, counts: .init()), [])
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: shiftKey, counts: .init()), [up(.shift)])

        // Shift first, then ⌘ (⌘⇧4 that way round): never armed.
        _ = k.modifiersChanged(to: HeldModifiers(shift: true), keyCode: shiftKey, counts: .init())
        _ = k.modifiersChanged(to: shifted, keyCode: leftCmd, counts: .init())
        XCTAssertFalse(k.isArmed)
    }

    func testNoLoneWinAfterAKeyOrAChordOrFocusLost() {
        var k = loneTracker()
        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.keyEquivalent(character: "r", held: left, connected: true, hasKey: true),
                       .key(before: [down(.win)]))
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [up(.win)])

        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        _ = k.key(down: true, held: left)
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [up(.win)])

        _ = k.modifiersChanged(to: left, keyCode: leftCmd, counts: .init())
        XCTAssertEqual(k.releaseAll(), [])
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [])
    }

    func testANewPressAfterFocusLostIsNotLone() {
        // The release of a press that started in another app arrives with nothing armed.
        var k = loneTracker()
        XCTAssertEqual(k.modifiersChanged(to: none, keyCode: leftCmd, counts: .init()), [])
    }

    // MARK: - Focus

    func testFocusLostLetsGoOfEverything() {
        var k = tracker(.ctrl, .win)
        let all = HeldModifiers(shift: true, option: true, leftCommand: true, rightCommand: true)
        _ = k.modifiersChanged(to: all, keyCode: rightCmd, counts: .init())
        _ = k.key(down: true, held: all)
        XCTAssertEqual(k.sent, [.ctrl, .shift, .alt, .win])
        XCTAssertEqual(k.releaseAll(), [up(.ctrl), up(.shift), up(.alt), up(.win)])
        XCTAssertEqual(k.sent, [])
        // Back in the session with the keys still held: the next key presses them again.
        XCTAssertEqual(k.key(down: true, held: all)?.before,
                       [down(.ctrl), down(.shift), down(.alt), down(.win)])
    }

    func testLetGo() {
        var k = tracker(.ctrl, .ctrl)
        let option = HeldModifiers(option: true)
        _ = k.modifiersChanged(to: option, keyCode: 58, counts: .init())
        XCTAssertEqual(k.letGo(.alt), [up(.alt)])
        XCTAssertEqual(k.letGo(.alt), [])
    }
}
