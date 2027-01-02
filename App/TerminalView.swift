// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import SwiftTerm
import MRNGCore
import AppKit

/// Cursor blink speed for the embedded terminal. `off` = steady block, no blink.
enum CursorBlinkSpeed: String, CaseIterable, Identifiable {
    case off, slow, medium, fast
    var id: String { rawValue }
    /// Localized label used in Settings.
    var label: String {
        switch self {
        case .off:    return t("Blink.Off")
        case .slow:   return t("Blink.Slow")
        case .medium: return t("Blink.Medium")
        case .fast:   return t("Blink.Fast")
        }
    }
    /// Opacity-animation duration (auto-reverses). Only meaningful when != off.
    var duration: CFTimeInterval {
        switch self {
        case .off: return 0
        case .slow: return 1.2
        case .medium: return 0.7
        case .fast: return 0.3
        }
    }
}

/// When an SSH, Telnet or SFTP tab closes by itself once its session has ended: PuTTY's
/// "Close window on exit", with its three settings in its order.
enum TerminalCloseOnExit: String, CaseIterable, Identifiable {
    case always
    /// The tab stays, as it always did. The default.
    case never
    /// Only after a session that ended normally, as after exit or logout. One that could not
    /// connect, was refused or broke keeps its tab, with the reason in it.
    case clean
    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return t("Settings.TerminalCloseOnExit.Always")
        case .never: return t("Settings.TerminalCloseOnExit.Never")
        case .clean: return t("Settings.TerminalCloseOnExit.Clean")
        }
    }

    /// Whether a session ended the way "Only on clean exit" means. `status` is what SwiftTerm
    /// reports: on macOS (1.21, its forkpty path) waitpid's raw status, not the exit code, and
    /// nil when reading the terminal failed. `connected`: the program got through to the server.
    static func endedCleanly(_ kind: Session.Kind, status: Int32?, connected: Bool) -> Bool {
        switch kind {
        case .ssh, .sftp:
            // Both exit with 255 on an error of their own (no connection, logon refused,
            // connection lost) and otherwise with the status of the remote session, whatever
            // it is. A process killed by a signal did not end cleanly either.
            guard let status, status & 0x7f == 0 else { return false }
            return (status >> 8) & 0xff != 255
        case .telnet:
            // Telnet exits with 1 both when the server closes the session and when it never
            // got through, so what tells the two apart is whether it got through.
            return connected
        default:
            return false
        }
    }
}

/// Terminal with PuTTY-style behavior: copy-on-select + right-click paste.
///
/// In addition:
///   * **Auto-scroll while drag-selecting** when the cursor leaves the view
///     vertically. SwiftTerm sets `autoScrollDelta` in `mouseDragged` but does
///     not schedule the consuming timer (upstream bug). We schedule it here
///     and re-post a synthetic drag at each tick so the selection extends
///     over the newly-revealed lines.
///   * **Configurable cursor blink speed**. SwiftTerm hardcodes the animation
///     duration to 0.7s in `MacCaretView.updateAnimation` and `caretView` is
///     `internal`, so we reach it via `Mirror` and override the layer
///     animation directly. DECSCUSR is used for steady vs blink toggle.
///   * **Dynamic tab title** via OSC 0/1/2 — delegated to a `TerminalCoordinator`
///     stored on the SwiftUI Coordinator so that `setTerminalTitle` can flow
///     into the model and re-render the SessionTabBar.
final class MRNGTerminalView: LocalProcessTerminalView, SessionPreviewing {
    /// What the terminal shows right now, drawn off screen — the tab may be hidden.
    func previewImage() -> CGImage? {
        guard bounds.width > 1, bounds.height > 1,
              let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    private var mouseUpMonitor: Any?
    private var wheelMonitor: Any?
    private var shiftClickMonitor: Any?
    private var wordMotionMonitor: Any?
    private var autoScrollTimer: Timer?
    private var lastDragWindowLocation: NSPoint?
    /// > 0 = scroll DOWN (cursor below view, want newer content),
    /// < 0 = scroll UP (cursor above view, want older content).
    private var autoScrollLinesPerTick: Int = 0
    /// Re-applies blink animation after focus changes (SwiftTerm resets it in
    /// `becomeFirstResponder`).
    private var focusObserver: Any?
    private var currentBlinkSpeed: CursorBlinkSpeed = .medium
    /// Whether this view is the tab on screen right now.
    ///
    /// Every session in a window lives in one ZStack, all with the same frame, the inactive
    /// ones merely at zero opacity (that is what keeps their ssh process alive across tab
    /// switches). The event monitors below run for all of them and cannot tell which is
    /// which by geometry — every view reports the pointer as being inside it. SwiftUI knows,
    /// so it tells us.
    var isActiveTab = false
    /// Leftover fraction of a line from a precise (trackpad) scroll.
    private var preciseScrollRemainder: CGFloat = 0

    // MARK: - Answering the password prompt
    //
    // ssh reads its password from the terminal on purpose, so that no script can supply
    // one. sshpass exists to get around that: it builds a pseudo-terminal, watches what ssh
    // writes to it, and types the password when it sees the prompt. Its own matcher is the
    // string "assword:", which catches both spellings — the whole trick is that plain.
    //
    // This app already owns the pseudo-terminal, so it is in the position sshpass has to
    // fabricate. Doing it here removes the external dependency, and keeps the password out
    // of another process entirely.

    /// Passwords still owed, under the number SSHPrompt gives their machine: 0 is the target,
    /// 1 the jump host in front of it, 2 the one before that.
    private var pendingAnswers: [Int: String] = [:]
    /// After this, stop watching. Authentication is the first thing that happens; anything
    /// asking for a password later in the session is somebody else's business.
    private var promptDeadline: Date?
    /// Tail of what the remote has written, kept short — only the end of it can be a prompt.
    private var recentOutput = ""

    /// Arm the answers for one connection attempt. Called at spawn.
    ///
    /// `passwords` has one for every machine, in the order ssh logs on to them: the jump hosts,
    /// then the target. A machine with none saved keeps its place with an empty one.
    func armPasswordPrompts(_ passwords: [String]) {
        recentOutput = ""
        pendingAnswers = [:]
        for (machine, password) in passwords.reversed().enumerated() where !password.isEmpty {
            pendingAnswers[machine] = password
        }
        guard !pendingAnswers.isEmpty else { return }
        promptDeadline = Date().addingTimeInterval(15)
    }

    /// Stop watching, for good. Called on the first key the user types, and when nothing has
    /// asked for fifteen seconds.
    ///
    /// The keystroke is the guard sshpass cannot have: once you have touched the keyboard,
    /// either you are at a shell or you are answering the prompt yourself, and in both cases
    /// nothing later in this session should be answered for you. It is what keeps a `sudo`
    /// run seconds after connecting from being handed the connection's password.
    func disarmPasswordPrompt() {
        pendingAnswers = [:]
        promptDeadline = nil
        recentOutput = ""
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        lookForConnection(in: slice)
        answerPromptIfPresent(slice)
    }

    // MARK: - Noticing the connection
    //
    // No program reports that it got through, so the app goes by what each one does at that
    // moment:
    //
    //   * ssh takes the terminal out of line mode as the session opens, to send every key as
    //     it is typed. Until then it only turns the echo off, for a password. The same goes
    //     through jump hosts, a ProxyCommand and a connection shared with ControlMaster, and
    //     nothing is added to ssh's options that ~/.ssh/config may set too.
    //   * sftp stays in line mode, even at its own prompt, and writes "Connected to host."
    //   * telnet writes "Escape character is '^]'.", before anything from the server and only
    //     once connected (checked with the telnet Homebrew installs, Apple's BSD telnet from
    //     remote_cmds).
    //   * an external tool connects to nothing the app knows of: running is all it does.

    /// The session opened on the server, or the external tool started. Stays true once the
    /// session has ended.
    private(set) var connected = false
    var onConnected: () -> Void = {}

    private enum ConnectionSign {
        case leavesLineMode
        case writes(Data)
    }
    /// What is still waited for; nil once it came, or when there is nothing to wait for.
    private var awaitedSign: ConnectionSign?
    /// The end of what was written, kept in case the sign comes in two pieces.
    private var outputTail = Data()
    private var lineModeTimer: Timer?

    /// Called at spawn.
    func watchForConnection(of session: Session) {
        switch session.kind {
        case .ssh:
            awaitedSign = .leavesLineMode
            // Looked at whenever something arrives, and on a timer for the server that says
            // nothing after the logon.
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkLineMode() }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            lineModeTimer = timer
        case .sftp:
            // The whole line: a server's banner, which comes first, may well say "Connected to"
            // something. sftp names the host as it was given, without an IPv6 address's brackets.
            let host = session.node.hostname.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            awaitedSign = .writes(Data("Connected to \(host).".utf8))
        case .telnet:
            awaitedSign = .writes(Data("Escape character is".utf8))
        case .externalTool:
            // Not at once: this runs while SwiftUI makes the view, when the model may not change.
            DispatchQueue.main.async { [weak self] in self?.noteConnected() }
        default:
            break
        }
    }

    private func lookForConnection(in slice: ArraySlice<UInt8>) {
        switch awaitedSign {
        case nil:
            return
        case .leavesLineMode:
            checkLineMode()
        case .writes(let sign):
            outputTail.append(contentsOf: slice)
            if outputTail.range(of: sign) != nil {
                noteConnected()
            } else {
                outputTail = Data(outputTail.suffix(sign.count - 1))
            }
        }
    }

    private func checkLineMode() {
        guard process.running else { stopLooking(); return }
        var modes = termios()
        guard tcgetattr(process.childfd, &modes) == 0 else { return }
        if modes.c_lflag & tcflag_t(ICANON) == 0 { noteConnected() }
    }

    private func noteConnected() {
        stopLooking()
        connected = true
        onConnected()
    }

    private func stopLooking() {
        awaitedSign = nil
        outputTail = Data()
        lineModeTimer?.invalidate()
        lineModeTimer = nil
    }

    private func answerPromptIfPresent(_ slice: ArraySlice<UInt8>) {
        guard !pendingAnswers.isEmpty, let deadline = promptDeadline else { return }
        guard Date() < deadline else { disarmPasswordPrompt(); return }

        recentOutput += String(decoding: slice, as: UTF8.self)
        if recentOutput.count > 300 { recentOutput = String(recentOutput.suffix(300)) }

        // ssh starts its prompt on a line of its own. What stands above it is no part of it: a
        // banner about passwords, over a prompt for a code, is not a question for one.
        let tail = recentOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline).last ?? ""
        // A passphrase unlocks a private key and is not this password; answering it with the
        // account's password would hand it to the wrong prompt entirely.
        guard !tail.lowercased().contains("passphrase") else { return }
        // Both "Password:" and "password:" end in the colon, which is what makes it a prompt
        // rather than a sentence mentioning one.
        guard tail.contains("assword"), tail.hasSuffix(":") else { return }

        // A password goes only to the machine it was saved for, and which one is asking is not
        // read from the prompt (see SSHPrompt). A machine with none saved is left for the user
        // to answer, and so is one that asks again, because the password was wrong.
        guard let machine = SSHPrompt.machineAsking(under: process.shellPid),
              let password = pendingAnswers[machine] else { return }
        // The machines before this one are behind: ssh got past them, asking or not.
        pendingAnswers = pendingAnswers.filter { $0.key < machine }
        recentOutput = ""
        // Each machine in the chain gets its own fifteen seconds; a slow bastion must not
        // eat the budget the target still needs.
        promptDeadline = pendingAnswers.isEmpty ? nil : Date().addingTimeInterval(15)
        send(txt: password + "\r")
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupPuttyMouse()
        installMouseFixes()
        installKeyFixes()
        installFocusObserver()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupPuttyMouse()
        installMouseFixes()
        installKeyFixes()
        installFocusObserver()
    }

    private func setupPuttyMouse() {
        let rightClick = NSClickGestureRecognizer(target: self, action: #selector(rightClickPaste))
        rightClick.buttonMask = 0x2 // right button only (left stays for selection)
        addGestureRecognizer(rightClick)

        // Observe left mouse drag AND up: drag drives auto-scroll, up triggers
        // copy-on-select. SwiftTerm processes them too — we don't consume the event.
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseUp, .leftMouseDragged]
        ) { [weak self] event in
            guard let self, self.isActiveTab, event.window === self.window else { return event }
            switch event.type {
            case .leftMouseUp:
                self.stopAutoScroll()
                if self.selectionActive {
                    let pt = self.convert(event.locationInWindow, from: nil)
                    if self.bounds.contains(pt),
                       let text = self.getSelection(), !text.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            case .leftMouseDragged:
                self.handleDragForAutoScroll(event: event)
            default:
                break
            }
            return event
        }
    }

    // MARK: - Mouse: scrolling and selection vs. mouse reporting

    /// True while a Shift-drag is in progress, during which mouse reporting is suppressed.
    private var shiftSelecting = false

    /// SwiftTerm declares scrollWheel/mouseDown `public`, not `open`, so neither can be
    /// overridden from outside its module. Both are intercepted with an event monitor
    /// instead — the same mechanism the auto-scroll fix above already uses. Returning nil
    /// consumes the event so SwiftTerm never sees it.
    private func installMouseFixes() {
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self, self.isActiveTab, event.window === self.window,
                  self.hitTestIsMine(event) else { return event }
            return self.handleScroll(event) ? nil : event
        }
        shiftClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp]
        ) { [weak self] event in
            guard let self, self.isActiveTab, event.window === self.window else { return event }
            if event.type == .leftMouseDown,
               event.modifierFlags.contains(.shift), self.allowMouseReporting,
               self.hitTestIsMine(event) {
                // Shift is the conventional escape hatch from mouse reporting: without it,
                // a program that grabs the mouse (Midnight Commander, vim) takes every
                // click and text can never be selected for copying.
                self.shiftSelecting = true
                self.allowMouseReporting = false
            } else if event.type == .leftMouseUp, self.shiftSelecting {
                self.shiftSelecting = false
                self.allowMouseReporting = true
            }
            return event
        }
    }

    private func hitTestIsMine(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// Option+Left / Option+Right as word motion, for when Option is not acting as Meta.
    ///
    /// With Meta off, Option belongs to the keyboard layout: that is the whole point, since
    /// on a Turkish, German or Polish layout it is how you type `@`, `[` or `{`. But AppKit
    /// then turns Option+arrow into `moveWordLeft:`, a selector SwiftTerm does not answer,
    /// and word jumping — which no layout needs Option for — would be lost with it. These
    /// two are sent by hand so both things can be true at once. SwiftTerm's keyDown is
    /// `public`, not `open`, so a monitor is the only way in.
    private func installKeyFixes() {
        wordMotionMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isActiveTab, event.window === self.window else { return event }
            // Any key at all ends the one-shot password answer, whatever else this monitor
            // decides to do with the event afterwards.
            if self.window?.firstResponder === self { self.disarmPasswordPrompt() }
            // Only the four modifier keys count: AppKit also sets .numericPad and .function
            // on every arrow key, so comparing all device-independent flags never matched
            // and Option+arrow reached SwiftTerm, which drops it.
            guard !self.optionAsMetaKey,
                  self.window?.firstResponder === self,
                  event.modifierFlags.intersection([.shift, .control, .option, .command]) == .option
            else { return event }
            switch event.keyCode {
            case 123: self.send(txt: "\u{1b}b"); return nil   // Left
            case 124: self.send(txt: "\u{1b}f"); return nil   // Right
            default:  return event
            }
        }
    }

    /// Wheel on the alternate screen. SwiftTerm scrolls its own scrollback and never looks
    /// at the terminal state — but the alternate screen, which `mc`, `less` and `vim` run
    /// on, HAS no scrollback, so the wheel did nothing at all and the only way through a
    /// file was Page Down. Send cursor keys there, which is what those programs expect.
    ///
    /// Returns true when the event was handled and should not reach SwiftTerm.
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard getTerminal().isCurrentBufferAlternate else { return false }
        let lines = wheelLines(event)
        // A precise scroll that has not added up to a whole line yet is still ours: the
        // alternate screen has no scrollback for SwiftTerm to move, so passing it on would
        // do nothing except let the remainder go to waste.
        guard lines != 0 else { return true }
        // Application cursor mode changes the arrow encoding (SS3 rather than CSI).
        let app = getTerminal().applicationCursor
        let up = app ? "\u{1b}OA" : "\u{1b}[A"
        let down = app ? "\u{1b}OB" : "\u{1b}[B"
        send(txt: String(repeating: lines > 0 ? up : down, count: min(abs(lines), 5)))
        return true
    }

    /// How many lines a wheel event asks for. Positive = towards older content.
    ///
    /// A mouse reports whole notches in `deltaY`. A trackpad does not: it reports points in
    /// `scrollingDeltaY`, dozens of events per gesture, and `deltaY` is frequently rounded
    /// to zero for anything short of a hard flick. Reading `deltaY` therefore looked like a
    /// trackpad that had stopped scrolling entirely. Precise deltas are summed here and
    /// spent a line at a time, so a slow drag moves smoothly instead of not at all.
    private func wheelLines(_ event: NSEvent) -> Int {
        guard event.hasPreciseScrollingDeltas else {
            let notches = event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY
            guard notches != 0 else { return 0 }
            // A notch is worth at least one line, however small the device reports it.
            return notches > 0 ? max(1, Int(notches.rounded())) : min(-1, Int(notches.rounded()))
        }
        if event.phase == .began { preciseScrollRemainder = 0 }
        preciseScrollRemainder += event.scrollingDeltaY
        let lineHeight = max(1, bounds.height / CGFloat(max(1, getTerminal().rows)))
        let whole = (preciseScrollRemainder / lineHeight).rounded(.towardZero)
        guard whole != 0 else { return 0 }
        preciseScrollRemainder -= whole * lineHeight
        return Int(whole)
    }

    @objc private func rightClickPaste() {
        // The Return pressed next is for what was pasted.
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            pasteIntoTerminal(text)
        }
    }

    /// Cmd+V. SwiftTerm's own `paste` wraps the text in bracketed-paste markers but never
    /// converts the line endings, so it hits the same problem as the right-click path.
    override func paste(_ sender: Any) {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            pasteIntoTerminal(text)
        }
    }

    /// Paste the way a terminal has to.
    ///
    /// Newlines become CR: the Enter key sends CR (0x0D), and the tty turns that into a
    /// newline for the application (ICRNL). Sending LF (0x0A) instead delivers ^J straight
    /// to whatever is running — and in nano ^J is the *Justify* command, so pasting a
    /// certificate silently reflowed it into two columns instead of inserting it.
    ///
    /// The run is also wrapped in bracketed-paste markers when the remote turned that mode
    /// on (DECSET 2004), which is what tells an editor "this is pasted text, insert it
    /// literally" — no command interpretation, no auto-indent stair-stepping.
    private func pasteIntoTerminal(_ raw: String) {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        let bracketed = getTerminal().bracketedPasteMode
        if bracketed { send(data: EscapeSequences.bracketedPasteStart[0...]) }
        send(txt: text)
        if bracketed { send(data: EscapeSequences.bracketedPasteEnd[0...]) }
    }

    // MARK: - Auto-scroll during drag selection

    private func handleDragForAutoScroll(event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        lastDragWindowLocation = event.locationInWindow
        // NSView is non-flipped: y=0 is bottom. Below view → pt.y < 0.
        // Above view → pt.y > bounds.height.
        let edgeMargin: CGFloat = 6
        if pt.y < edgeMargin {
            let dist = max(0, edgeMargin - pt.y)
            autoScrollLinesPerTick = max(1, Int(dist / 10) + 1)
            startAutoScrollIfNeeded()
        } else if pt.y > bounds.height - edgeMargin {
            let dist = max(0, pt.y - (bounds.height - edgeMargin))
            autoScrollLinesPerTick = -max(1, Int(dist / 10) + 1)
            startAutoScrollIfNeeded()
        } else {
            stopAutoScroll()
        }
    }

    private func startAutoScrollIfNeeded() {
        if autoScrollTimer != nil { return }
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tickAutoScroll()
        }
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        autoScrollLinesPerTick = 0
    }

    private func tickAutoScroll() {
        let n = autoScrollLinesPerTick
        if n == 0 { return }
        if n > 0 { scrollDown(lines: n) } else { scrollUp(lines: -n) }
        // Post a synthetic drag at the same window location. After the scroll the
        // row-buffer under the cursor has changed, so SwiftTerm.dragExtend will
        // extend the selection by N rows. We can't call super.mouseDragged because
        // it's `public` (not `open`).
        guard let win = window, let loc = lastDragWindowLocation else { return }
        if let synth = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: loc,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        ) {
            NSApp.postEvent(synth, atStart: false)
        }
    }

    // MARK: - Cursor blink speed

    /// Applies the blink speed. Off → DECSCUSR steady block. Slow/Medium/Fast →
    /// DECSCUSR blink block + custom CABasicAnimation on the (internal) caretView
    /// reached via reflection.
    func applyCursorBlinkSpeed(_ speed: CursorBlinkSpeed) {
        currentBlinkSpeed = speed
        // DECSCUSR: 2 = steady block, 1 = blink block.
        let code: String = (speed == .off) ? "\u{1B}[2 q" : "\u{1B}[1 q"
        terminal.feed(text: code)
        DispatchQueue.main.async { [weak self] in self?.reapplyCursorAnimation() }
    }

    private func reapplyCursorAnimation() {
        let mirror = Mirror(reflecting: self)
        guard let cv = mirror.children.first(where: { $0.label == "caretView" })?.value as? NSView,
              let layer = cv.layer else { return }
        layer.removeAllAnimations()
        layer.opacity = 1
        guard currentBlinkSpeed != .off else { return }
        let anim = CABasicAnimation(keyPath: #keyPath(CALayer.opacity))
        anim.duration = currentBlinkSpeed.duration
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.fromValue = 1.0
        anim.toValue = 0.0
        anim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(anim, forKey: #keyPath(CALayer.opacity))
    }

    /// SwiftTerm calls `caretView.updateCursorStyle()` in `becomeFirstResponder`
    /// (line 723 in MacTerminalView.swift), which resets the animation to its
    /// default 0.7s. Re-apply on any key-window change.
    private func installFocusObserver() {
        focusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.reapplyCursorAnimation() }
        }
    }

    deinit {
        autoScrollTimer?.invalidate()
        lineModeTimer?.invalidate()
        if let m = mouseUpMonitor { NSEvent.removeMonitor(m) }
        if let m = wheelMonitor { NSEvent.removeMonitor(m) }
        if let m = shiftClickMonitor { NSEvent.removeMonitor(m) }
        if let m = wordMotionMonitor { NSEvent.removeMonitor(m) }
        if let o = focusObserver { NotificationCenter.default.removeObserver(o) }
    }
}

/// Separate delegate so that PuttyTerminalView isn't its own processDelegate —
/// avoids infinite recursion in MacLocalTerminalView, which forwards
/// `hostCurrentDirectoryUpdate` / `processTerminated` to `processDelegate`.
final class TerminalCoordinator: NSObject, LocalProcessTerminalViewDelegate {
    var onTitleChange: (String) -> Void = { _ in }
    var onProcessExit: (Int32?) -> Void = { _ in }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { [self] in onProcessExit(exitCode) }
    }
    /// SwiftTerm receives OSC 0/1/2 (set window title) and forwards here.
    /// On SSH remote, the remote shell's precmd writes "user@host:cwd" →
    /// arrives here and the tab title updates live.
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        onTitleChange(title)
    }
}

extension SSHArguments.BadName: @retroactive LocalizedError {
    public var errorDescription: String? { String(format: t(isJumpHost ? "SSH.BadJumpHost" : "SSH.BadName"), shown) }
}

/// SwiftUI wrapper over SwiftTerm's LocalProcessTerminalView. Spawns the system
/// ssh/telnet/sftp in a PTY embedded in the tab.
struct TerminalContainer: NSViewRepresentable {
    let session: Session
    let isActive: Bool
    let fontSize: Double
    var theme: String = TerminalThemes.stock
    var cursorBlinkSpeed: CursorBlinkSpeed = .medium
    var optionAsMetaKey: Bool = false
    var scrollbackLines: Int = 10000
    /// Called when the underlying terminal reports a new title via OSC 0/1/2.
    /// AppModel uses it to rename the SwiftUI tab live (e.g. `user@host:cwd`).
    var onTitleChange: (String) -> Void = { _ in }
    /// The session opened on the server, or the external tool started.
    var onConnected: () -> Void = {}
    /// The ssh/telnet/sftp process ended: the tab is dead until reconnected. True when the
    /// session ended cleanly (TerminalCloseOnExit.endedCleanly).
    var onEnded: (Bool) -> Void = { _ in }

    func makeCoordinator() -> TerminalCoordinator { TerminalCoordinator() }

    func makeNSView(context: Context) -> SessionHostView<MRNGTerminalView> {
        let term = MRNGTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        term.font = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        TerminalThemes.apply(theme, to: term)
        context.coordinator.onTitleChange = onTitleChange
        context.coordinator.onProcessExit = { [weak term] status in
            onEnded(TerminalCloseOnExit.endedCleanly(session.kind, status: status,
                                                     connected: term?.connected ?? false))
        }
        SessionViews.shared.register(session.id, term)
        term.processDelegate = context.coordinator
        // changeScrollback() is the supported way to resize the buffer: it updates
        // Buffer.scrollback and lines.maxLength in place and keeps existing content.
        // Setting terminal.options.scrollback does NOT survive — AppleTerminalView's
        // setupOptions runs on every layout and rebuilds TerminalOptions with the 500
        // default on top of it.
        term.terminal.changeScrollback(max(500, scrollbackLines))
        term.isActiveTab = isActive
        term.optionAsMetaKey = optionAsMetaKey
        term.onConnected = onConnected
        term.watchForConnection(of: session)
        // Arm before the process starts: ssh can ask for the password within milliseconds.
        if session.kind == .ssh || session.kind == .sftp {
            term.armPasswordPrompts(session.hops.map(\.password) + [session.password])
        }
        let launch = Self.command(for: session)
        term.startProcess(executable: launch.executable, args: launch.args,
                          environment: launch.environment, execName: nil)
        // The child has inherited the read end by now (SwiftTerm forks), so the parent's
        // copy has done its job. Leaving it open would keep the pipe from ever reaching EOF.
        launch.afterSpawn()
        // Apply blink after the child has had a moment to render the prompt.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            term.applyCursorBlinkSpeed(cursorBlinkSpeed)
        }
        let host = SessionHostView(content: term, hiddenSizing: .whenActive)
        host.isActive = isActive
        return host
    }

    func updateNSView(_ host: SessionHostView<MRNGTerminalView>, context: Context) {
        let term = host.content
        let desired = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        if term.font.pointSize != desired.pointSize {
            term.font = desired
        }
        TerminalThemes.apply(theme, to: term)
        // Re-apply on change so tabs that are already open pick up the new size too.
        let wantScrollback = max(500, scrollbackLines)
        if term.terminal.options.scrollback != wantScrollback {
            term.terminal.changeScrollback(wantScrollback)
        }
        context.coordinator.onTitleChange = onTitleChange
        term.applyCursorBlinkSpeed(cursorBlinkSpeed)
        // Must be kept current: the event monitors use it to stay out of the way of
        // whichever tab is actually on screen.
        term.isActiveTab = isActive
        term.optionAsMetaKey = optionAsMetaKey
        // The host sizes the terminal only while it is on screen; tell it which that is.
        host.isActive = isActive
        if isActive { WindowKeyboard.offer(to: term) } else { WindowKeyboard.takeBack(from: host) }
    }

    /// What to spawn, plus the cleanup the parent owes once the child exists.
    struct Launch {
        let executable: String
        let args: [String]
        /// nil = inherit the terminal's usual environment (SwiftTerm's default).
        var environment: [String]? = nil
        /// Runs after the fork: closes the parent's end of anything handed to the child.
        var afterSpawn: () -> Void = {}
    }

    /// What runs in the session's tab. When one of its names cannot be given to ssh or sftp, that
    /// is what the tab says, and it ends as with an ssh that did not connect.
    static func command(for session: Session) -> Launch {
        do {
            return try program(for: session)
        } catch {
            return Launch(executable: "/bin/sh",
                          args: ["-c", #"printf '%s\n' "$1"; exit 255"#, "sh", error.localizedDescription])
        }
    }

    private static func program(for session: Session) throws -> Launch {
        let node = session.node
        let host = node.hostname
        let port = node.port
        let user = session.username

        switch session.kind {
        case .ssh:
            // Always plain ssh. The password, when there is one, is answered by the terminal
            // itself once ssh asks for it — see armPasswordPrompt. sshpass used to do that
            // job from the outside and had to be installed separately; there is no reason to
            // shell out to a second process for a prompt this app can already see.
            let sshArgs = try ["-p", "\(port)"] + jumpArgs(session) + keyArgs(session) + keepAliveArgs()
                + knownHostsArgs() + SSHArguments.server(host, user: user)
            // A Quick Connect typed without a user: ask for one, as PuTTY does. Left to
            // itself ssh would log on as this Mac's account (or ~/.ssh/config's User),
            // which looks as if the app had filled it in. The answer goes to ssh as -l,
            // in front of the rest, so it stays one argument whatever is typed.
            if session.temporary && user.isEmpty {
                // 255 when nothing is typed, as for ssh's own errors: a logon given up is not
                // a clean exit, so Close tab on exit leaves the tab under Only on clean exit.
                let script = #"printf 'login as: '; IFS= read -r u || exit 255; "#
                    + #"[ -n "$u" ] || exit 255; exec /usr/bin/ssh -l "$u" "$@""#
                return Launch(executable: "/bin/sh", args: ["-c", script, "ssh"] + sshArgs)
            }
            return Launch(executable: "/usr/bin/ssh", args: sshArgs)
        case .telnet:
            guard let telnet = Executables.telnet() else {
                return Launch(executable: "/bin/echo", args: [t("Telnet.NotFound")])
            }
            return Launch(executable: telnet.path, args: Executables.telnetArguments(host: host, port: port))
        case .sftp:
            return Launch(executable: "/usr/bin/sftp",
                          // SFTP spells the port with an uppercase -P, but reads -J the same way.
                          args: try ["-P", "\(port)"] + jumpArgs(session) + keyArgs(session) + keepAliveArgs()
                            + knownHostsArgs() + SSHArguments.sftpServer(host, user: user))
        case .externalTool:
            // The connection's values reach the shell in the environment, never in the command
            // line, which only refers to them: see ToolCommand. The user name, the domain and
            // the password are the session's, so they may come from 1Password.
            let tool = ToolCommand(template: session.template ?? "echo 'no command'", values: [
                .host: host, .username: user, .port: "\(port)", .domain: session.domain,
                .name: node.name, .description: node.descr, .password: session.password,
            ])
            return Launch(executable: "/bin/sh", args: ["-lc", tool.command],
                          environment: Terminal.getEnvironmentVariables(termName: "xterm-256color")
                              + tool.environment.map { "\($0.key)=\($0.value)" })
        default:
            return Launch(executable: "/bin/echo", args: ["Protocol not implemented in the terminal."])
        }
    }



    /// `-J hop,hop` for a session that goes through jump hosts, or nothing for a direct one.
    ///
    /// ssh dials the list left to right and tunnels each link through the one before it, so
    /// the order the model resolved them in is the order they go on the command line. No
    /// password appears here: those are answered on the terminal, one machine at a time.
    static func jumpArgs(_ session: Session) throws -> [String] {
        guard !session.hops.isEmpty else { return [] }
        return try SSHArguments.jump(through: session.hops.map { ($0.user, $0.host, $0.port) }) + jumpKeyArgs(session)
    }

    /// Settings: ssh asks the server every 30 seconds whether it is still there, and gives up
    /// after three questions left without an answer, two minutes at the latest after the server
    /// went away. Without it a session nobody types in only notices once macOS checks the idle
    /// connection, after two hours.
    static func keepAliveArgs() -> [String] {
        guard UserDefaults.standard.bool(forKey: "sshKeepAlive") else { return [] }
        return ["-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3"]
    }

    /// The key this session logs on with, when its 1Password item is an SSH key.
    static func keyArgs(_ session: Session) -> [String] {
        guard !session.publicKey.isEmpty, let file = try? SSHAgentKey.write(session.publicKey, in: keysDirectory)
        else { return [] }
        return SSHAgentKey.options(file)
    }

    /// The same for the jump hosts, which do not see options given to the target.
    private static func jumpKeyArgs(_ session: Session) -> [String] {
        let keys = session.hops.compactMap { hop -> (host: String, publicKeyFile: URL)? in
            guard !hop.publicKey.isEmpty, let file = try? SSHAgentKey.write(hop.publicKey, in: keysDirectory)
            else { return nil }
            return (hop.host, file)
        }
        // The temporary folder, because its path has no spaces (see writeJumpConfiguration).
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mRemoteNXT-ssh")
        guard let file = try? SSHAgentKey.writeJumpConfiguration(keys, in: folder) else { return [] }
        return ["-F", file.path]
    }

    /// Public keys only: what ssh needs in order to pick one of the agent's keys.
    private static var keysDirectory: URL { AppSupport.directory.appendingPathComponent("keys") }

    /// App-specific known_hosts (separate from ~/.ssh/known_hosts), so we don't
    /// collide with old system entries and we can auto-accept on first connect.
    private static func knownHostsArgs() -> [String] {
        let file = AppSupport.directory.appendingPathComponent("known_hosts")
        KnownHosts.bringKeys(to: file)
        return KnownHosts.options(file)
    }
}
