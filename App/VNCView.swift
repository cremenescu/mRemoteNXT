// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine
import MRNGCore

/// A VNC session's tab: the remote desktop, fitted into the tab or shown at one remote pixel
/// per point with scroll bars, the server's pointer, and the Mac's mouse, keyboard and
/// clipboard sent to the server.
final class VNCNSView: NSView, VNCClientDelegate, SessionPreviewing {
    private let session: Session
    private var client: VNCClient?
    private var didStart = false
    /// Between the end of the handshake and the end of the connection.
    private var connected = false
    private var didConnectOnce = false
    /// Apple's server (Screen Sharing / Remote Management): Command goes there as Command.
    private var serverIsMac = false
    /// The remote desktop's size in pixels; zero until the server has said.
    private var desktop = CGSize.zero
    private var lastImage: CGImage?

    /// Called when the session is on.
    var onConnected: (() -> Void)?
    /// Called on disconnect AFTER a successful connection (not on connect failure).
    var onDisconnect: (() -> Void)?
    /// Called whenever the session stops, failed connections included: the tab is dead.
    var onEnded: (() -> Void)?

    private let scrollView = NSScrollView()
    private let desktopView = VNCDesktopView()
    /// The desktop's image, placed by hand in both modes (see imageRect), so the mouse is
    /// mapped through exactly the rectangle the image is drawn in.
    private let imageLayer = CALayer()
    private let overlay = VNCOverlayView()
    private var statusLayer: CATextLayer?
    /// What stands there, to be written again when the language changes.
    private var statusText: (() -> String)?
    private var languageNews: AnyCancellable?

    private var cadObserver: NSObjectProtocol?
    private var resignKeyObserver: NSObjectProtocol?
    private var clipboardTimer: Timer?
    /// The pasteboard's change count last sent to the server, or written from it.
    private var lastPasteboardChange = -1

    // Input as the server last heard it, so it can be let go when the tab loses the keyboard.
    private var sentCtrl = false
    private var sentShift = false
    private var sentAlt = false
    private var sentSuper = false
    /// Mac key code -> the keysym its press sent, so the release names the same key even
    /// when the modifiers changed in between.
    private var pressedKeys: [UInt16: UInt32] = [:]
    private var buttons: Int32 = 0
    private var lastPointer: (x: Int32, y: Int32) = (0, 0)
    private var wheelX: CGFloat = 0
    private var wheelY: CGFloat = 0

    /// The desktop fitted into the tab, keeping its proportions; off = one remote pixel per
    /// point, scrolled. From the connection, changed for this tab from the tab's menu.
    var fits: Bool {
        didSet { if fits != oldValue { applyMode() } }
    }

    /// The remote screen is only watched: no mouse, keyboard or clipboard goes to it.
    var viewOnly: Bool {
        didSet { if viewOnly && !oldValue { releaseInput() } }
    }

    init(session: Session) {
        self.session = session
        fits = session.vncFitsNow
        viewOnly = session.vncViewOnlyNow
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        desktopView.owner = self
        desktopView.wantsLayer = true
        desktopView.layer?.backgroundColor = NSColor.black.cgColor
        imageLayer.contentsGravity = .resize
        // A frame or a size change is a fact, not something to animate.
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
                              "frame": NSNull(), "hidden": NSNull()]
        desktopView.layer?.addSublayer(imageLayer)

        scrollView.documentView = desktopView
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .black
        scrollView.contentView.backgroundColor = .black
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        // Scroll bars that stay put: the wheel belongs to the remote desktop, so they are the
        // way to move around it.
        scrollView.scrollerStyle = .legacy
        addSubview(scrollView)

        overlay.wantsLayer = true
        addSubview(overlay)

        applyMode()
        let host = session.node.hostname
        showStatus(String(format: t("VNC.Connecting"), host))
        languageNews = LanguageManager.shared.objectWillChange.sink { [weak self] in self?.writeStatus() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }

    deinit {
        client?.stop()
        clipboardTimer?.invalidate()
        if let obs = cadObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = resignKeyObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func stop() {
        stopped = true
        dismissServerQuestion()
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        client?.stop()
    }
    /// Set once the session is closed: an answer about its server arriving after that is ignored.
    private var stopped = false
    /// "Connect Once" was the answer. A server that hung up while it waited for it is connected to
    /// again, and the same answer holds.
    private var allowedOnce = false
    /// The question about the server on screen, so a closed session can take it down.
    private weak var serverAlert: NSAlert?

    private func dismissServerQuestion() {
        guard let sheet = serverAlert?.window, let parent = sheet.sheetParent else { return }
        parent.endSheet(sheet, returnCode: .cancel)
    }

    func previewImage() -> CGImage? { lastImage }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let obs = resignKeyObserver { NotificationCenter.default.removeObserver(obs) }
        resignKeyObserver = nil
        if let w = window {
            // Keys held while the window goes to the background never see their release here.
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { [weak self] _ in
                self?.releaseInput()
            }
        }
        startIfNeeded()
    }

    /// Called from the SwiftUI container on every update.
    func ensureStarted() { startIfNeeded() }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        overlay.frame = bounds
        layoutDesktop()
        layoutStatus()
        if abs(displayScale() - cursorScale) > 0.01 { makeCursor() }
        startIfNeeded()
    }

    // MARK: - Connection

    private func startIfNeeded() {
        guard !didStart, window != nil else { return }
        didStart = true
        let node = session.node
        if node.vncUsesProxy {
            showStatus(t("VNC.Reason.ProxyUnsupported"))
            DispatchQueue.main.async { [weak self] in self?.onEnded?() }
            return
        }
        // UltraVNC's MS-Logon takes the Windows account as DOMAIN\user.
        var user = session.username
        if node.vncLogon == .windows, !session.domain.isEmpty, !user.contains("\\"), !user.contains("@") {
            user = session.domain + "\\" + user
        }
        let c = VNCClient(host: node.hostname, port: Int32(node.port), username: user,
                          password: session.password, encodings: node.vncEncoding.libVNCList,
                          eightBitColor: node.vncEightBitColor, windowsLogon: node.vncLogon == .windows)
        c.delegate = self
        client = c
        c.start()

        let sessionID = session.id
        cadObserver = NotificationCenter.default.addObserver(
            forName: .mrngSendCAD, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as? UUID) == sessionID else { return }
            self.sendCtrlAltDel()
        }
    }

    private var canSendInput: Bool { connected && !viewOnly && client != nil }

    func sendCtrlAltDel() {
        guard canSendInput, let c = client else { return }
        c.key(Keysym.controlL, down: true)
        c.key(Keysym.altL, down: true)
        c.key(Keysym.delete, down: true)
        c.key(Keysym.delete, down: false)
        c.key(Keysym.altL, down: false)
        c.key(Keysym.controlL, down: false)
    }

    // MARK: - VNCClientDelegate

    func vncClient(_ client: VNCClient, didConnectWithWidth width: Int32, height: Int32,
                   desktopName: String, serverIsMac: Bool) {
        connected = true
        didConnectOnce = true
        self.serverIsMac = serverIsMac
        desktop = CGSize(width: Int(width), height: Int(height))
        needsLayout = true
        startClipboard()
        onConnected?()
    }

    func vncClient(_ client: VNCClient, didUpdate image: CGImage) {
        clearStatus()
        lastImage = image
        let size = CGSize(width: image.width, height: image.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        if size != desktop {
            desktop = size
            layoutDesktop()
        }
        CATransaction.commit()
        if abs(displayScale() - cursorScale) > 0.01 { makeCursor() }
    }

    // The optional methods carry their Objective-C names: a Swift name off by a word would
    // compile and never be called.
    @objc(vncClient:didUpdateCursor:hotSpot:)
    func vncClient(_ client: VNCClient, didUpdateCursor image: CGImage, hotSpot: CGPoint) {
        cursorSource = (image, hotSpot)
        makeCursor()
    }

    @objc(vncClient:didReceiveClipboardText:)
    func vncClient(_ client: VNCClient, didReceiveClipboardText text: String) {
        guard Self.clipboardEnabled else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        // Our own write: not something to send back.
        lastPasteboardChange = pb.changeCount
    }

    /// The connection is about to log on. A server that has proved who it is gets the password,
    /// and so does one the user let have it before; about any other the user is asked first.
    /// See VNCServerTrust for the order of the checks.
    @objc(vncClient:willLogOnVerified:passwordSent:reply:)
    func vncClient(_ client: VNCClient, willLogOnVerified verified: Bool, passwordSent: Bool,
                   reply: @escaping (Bool) -> Void) {
        guard !stopped else { reply(false); return }
        let servers = KnownServers.vnc
        let key = VNCServerTrust.key(host: client.host, port: Int(client.port))
        switch VNCServerTrust.evaluate(verified: verified, passwordSent: passwordSent,
                                       remembered: servers.server(for: key)) {
        case .logOn:
            if verified { servers.remember(key, verified: true) }
            reply(true)
        case .askNew where allowedOnce:
            reply(true)
        case .askNew:
            askAboutServer(client.host, key: key, changed: false, reply: reply)
        case .askChanged:
            askAboutServer(client.host, key: key, changed: true, reply: reply)
        }
    }

    /// Whether a server that cannot prove who it is may have the password, as a sheet on this
    /// window. The tab may not be the one on screen, so the title names the connection.
    /// `changed`: it did prove it before.
    private func askAboutServer(_ host: String, key: String, changed: Bool,
                                reply: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        if changed {
            // The dangerous case: Return does not go on either.
            alert.alertStyle = .critical
            alert.messageText = String(format: t("VNC.Trust.ChangedTitle"), host, session.node.name)
            alert.informativeText = t("VNC.Trust.ChangedBody")
            alert.addButton(withTitle: t("Cert.Cancel"))
            alert.addButton(withTitle: t("VNC.Trust.ConnectAnyway"))
            alert.cancelWithFirstButton()
        } else {
            alert.alertStyle = .warning
            alert.messageText = String(format: t("VNC.Trust.NewTitle"), host, session.node.name)
            alert.informativeText = t("VNC.Trust.NewBody")
            alert.addButton(withTitle: t("Cert.TrustAndRemember"))
            alert.addButton(withTitle: t("Cert.ConnectOnce"))
            alert.addButton(withTitle: t("Cert.Cancel"))
            alert.buttons[2].keyEquivalent = "\u{1b}"
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            // The session was closed while the question was up: nobody to log on any more.
            guard let self, !self.stopped else { reply(false); return }
            switch (response, changed) {
            case (.alertFirstButtonReturn, false), (.alertSecondButtonReturn, true):
                KnownServers.vnc.remember(key, verified: false)
                reply(true)
            case (.alertSecondButtonReturn, false):
                self.allowedOnce = true
                reply(true)
            default:
                reply(false)
            }
        }
        guard let window else { finish(alert.runModal()); return }
        serverAlert = alert
        alert.beginSheetModal(for: window, completionHandler: finish)
    }

    func vncClient(_ client: VNCClient, didDisconnectWithError error: String?, reason: String?) {
        connected = false
        dismissServerQuestion()
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        // The explanation first; LibVNCClient's own wording under it.
        if let reason {
            showStatus(t(reason) + (error.map { "\n" + $0 } ?? ""))
        } else {
            showStatus(error ?? t("RDP.Disconnected"))
        }
        onEnded?()
        if didConnectOnce { onDisconnect?() }
    }

    // MARK: - Clipboard

    /// Settings: text goes both ways between the Mac and every VNC server. On by default.
    static var clipboardEnabled: Bool {
        UserDefaults.standard.object(forKey: "vncClipboard") as? Bool ?? true
    }

    /// The Mac's clipboard goes to the server of the tab on screen: what was copied before
    /// the tab was opened or picked goes when it is, then every change while it stays. A
    /// server in a tab out of sight is not sent what is copied for another one.
    private func startClipboard() {
        lastPasteboardChange = -1
        clipboardTimer?.invalidate()
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.sendPasteboardIfChanged()
        }
    }

    /// Asked by the timer, and before a key or a button goes down: what is copied and pasted
    /// at once has to get there before its Paste.
    private func sendPasteboardIfChanged() {
        guard canSendInput, Self.clipboardEnabled, isActiveTab, window?.isKeyWindow == true else { return }
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard count != lastPasteboardChange else { return }
        lastPasteboardChange = count
        // A clipboard of several megabytes is skipped rather than cut: half a text pasted
        // would look like the whole of it.
        guard let text = pb.string(forType: .string), !text.isEmpty, text.utf8.count <= 1 << 20 else { return }
        client?.sendClipboardText(text)
    }

    // MARK: - Layout

    private func applyMode() {
        scrollView.hasHorizontalScroller = !fits
        scrollView.hasVerticalScroller = !fits
        if fits {
            RDPNSView.applyInterpolation(to: imageLayer)
        } else {
            // On Retina one remote pixel is two by two device pixels: copied, not blurred.
            imageLayer.magnificationFilter = .nearest
            imageLayer.minificationFilter = .nearest
        }
        layoutDesktop()
        makeCursor()
    }

    /// Where the desktop is drawn inside desktopView, in its coordinates (origin bottom left).
    private func imageRect() -> CGRect {
        let b = desktopView.bounds
        guard desktop.width > 0, desktop.height > 0, b.width > 0, b.height > 0 else { return .zero }
        var size = desktop
        if fits {
            let s = min(b.width / desktop.width, b.height / desktop.height)
            size = CGSize(width: (desktop.width * s).rounded(), height: (desktop.height * s).rounded())
        }
        return CGRect(x: ((b.width - size.width) / 2).rounded(), y: ((b.height - size.height) / 2).rounded(),
                      width: size.width, height: size.height)
    }

    /// Sizes the scrolled area and places the image in it. Fitted, the area is the tab; at
    /// one pixel per point it is the desktop, or the tab where the tab is larger, the
    /// desktop centred in it.
    private func layoutDesktop() {
        let clipView = scrollView.contentView
        let clip = scrollView.contentSize
        let docSize = fits || desktop == .zero
            ? clip
            : CGSize(width: max(desktop.width, clip.width), height: max(desktop.height, clip.height))
        // The document is not flipped, so its origin is the bottom edge: keep the distance
        // between its top and the top of what is visible, or a window made taller would
        // slide the desktop down instead of showing more of it below.
        let old = desktopView.frame.size
        let fromTop = max(0, old.height - clipView.bounds.maxY)
        if old != docSize { desktopView.setFrameSize(docSize) }
        let maxY = max(0, docSize.height - clip.height)
        let maxX = max(0, docSize.width - clip.width)
        let origin = NSPoint(x: min(max(0, clipView.bounds.minX), maxX),
                             y: min(max(0, docSize.height - clip.height - fromTop), maxY))
        if clipView.bounds.origin != origin {
            clipView.scroll(to: origin)
            scrollView.reflectScrolledClipView(clipView)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = imageRect()
        CATransaction.commit()
    }

    // MARK: - Status overlay

    private func showStatus(_ text: @autoclosure @escaping () -> String) {
        statusText = text
        writeStatus()
    }

    private func writeStatus() {
        guard let text = statusText?() else { return }
        let tl = statusLayer ?? CATextLayer()
        tl.string = text
        tl.fontSize = 14
        tl.foregroundColor = NSColor.white.cgColor
        tl.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        tl.alignmentMode = .center
        tl.isWrapped = true
        tl.contentsScale = window?.backingScaleFactor ?? 2
        if statusLayer == nil { overlay.layer?.addSublayer(tl); statusLayer = tl }
        layoutStatus()
    }

    private func layoutStatus() {
        guard let tl = statusLayer, let text = tl.string as? String else { return }
        // As tall as the text wrapped to the tab's width: a reason with LibVNCClient's
        // wording under it runs to several lines in a narrow tab. Measured in the layer's
        // own font (Helvetica, as no other is set).
        let font = NSFont(name: "Helvetica", size: 14) ?? .systemFont(ofSize: 14)
        let measured = (text as NSString).boundingRect(
            with: NSSize(width: max(1, bounds.width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin], attributes: [.font: font])
        let h = max(31, ceil(measured.height) + 14)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tl.frame = CGRect(x: 0, y: bounds.midY - h / 2, width: max(1, bounds.width), height: h)
        CATransaction.commit()
    }

    private func clearStatus() {
        statusLayer?.removeFromSuperlayer()
        statusLayer = nil
        statusText = nil
    }

    // MARK: - Remote pointer

    /// The server's pointer, drawn by this Mac: the desktop image never contains it.
    private var remoteCursor: NSCursor?
    private var cursorSource: (image: CGImage, hot: CGPoint)?
    /// The scale the cursor was made at, so a new one is made only when it changes.
    private var cursorScale: CGFloat = 0

    /// Whether this session's tab is the one on screen. Hidden tabs stay alive in a ZStack,
    /// so only the one on screen may set the cursor or hear the mouse (see RDPNSView).
    var isActiveTab = false {
        didSet {
            guard isActiveTab != oldValue else { return }
            refreshTracking()
            if !isActiveTab {
                releaseInput()
                if let mine = remoteCursor, NSCursor.current === mine { NSCursor.arrow.set() }
            }
        }
    }

    /// Points per remote pixel, for the pointer: the desktop's own scale on screen, kept
    /// between half and double so the pointer stays usable on a far larger or smaller one.
    private func displayScale() -> CGFloat {
        guard fits, desktop.width > 0 else { return 1 }
        let r = imageRect()
        guard r.width > 0 else { return 1 }
        return max(0.5, min(2, r.width / desktop.width))
    }

    private func makeCursor() {
        guard let src = cursorSource else { return }
        let s = displayScale()
        cursorScale = s
        let size = NSSize(width: CGFloat(src.image.width) * s, height: CGFloat(src.image.height) * s)
        guard size.width >= 1, size.height >= 1 else { return }
        let hot = NSPoint(x: min(max(0, src.hot.x * s), size.width - 1),
                          y: min(max(0, src.hot.y * s), size.height - 1))
        remoteCursor = NSCursor(image: NSImage(cgImage: src.image, size: size), hotSpot: hot)
        applyCursorIfInside()
    }

    /// AppKit asks for the cursor only when the pointer crosses into the tracking area, so
    /// one already inside is given the new shape here.
    private func applyCursorIfInside() {
        guard isActiveTab, let w = window, w.isKeyWindow else { return }
        let p = desktopView.convert(w.mouseLocationOutsideOfEventStream, from: nil)
        guard desktopView.visibleRect.contains(p) else { return }
        let wanted = remoteCursor ?? .arrow
        if NSCursor.current !== wanted { wanted.set() }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard isActiveTab else { return }
        (remoteCursor ?? .arrow).set()
    }

    override func mouseEntered(with event: NSEvent) { applyCursorIfInside() }

    override func mouseExited(with event: NSEvent) {
        // Over the scroll bars, the Mac's arrow.
        if let mine = remoteCursor, NSCursor.current === mine { NSCursor.arrow.set() }
    }

    /// The tracking area covers the visible part of the desktop, not the scroll bars, and
    /// follows it as it scrolls. A hidden tab gets none.
    private func refreshTracking() {
        desktopView.trackingAreas.forEach(desktopView.removeTrackingArea)
        guard isActiveTab else { return }
        desktopView.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeInKeyWindow, .mouseMoved, .cursorUpdate, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil))
        applyCursorIfInside()
    }

    // MARK: - Mouse

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The event's position on the remote desktop, nil before the server has said its size.
    private func remotePoint(_ e: NSEvent) -> (x: Int32, y: Int32)? {
        let r = imageRect()
        guard r.width > 0, r.height > 0 else { return nil }
        let p = desktopView.convert(e.locationInWindow, from: nil)
        let x = Int32(((p.x - r.minX) / r.width * desktop.width).rounded(.down))
        let y = Int32(((r.maxY - p.y) / r.height * desktop.height).rounded(.down))
        return (min(max(0, x), Int32(desktop.width) - 1), min(max(0, y), Int32(desktop.height) - 1))
    }

    /// press / release: the button bits going down or up with this event.
    func mouse(_ e: NSEvent, press: Int32 = 0, release: Int32 = 0) {
        guard canSendInput else { buttons = 0; return }
        guard let p = remotePoint(e) else { return }
        if press != 0 { sendPasteboardIfChanged() }
        buttons = (buttons | press) & ~release
        lastPointer = p
        client?.pointerAt(x: p.x, y: p.y, buttons: buttons)
    }

    override func mouseMoved(with e: NSEvent) { mouse(e) }

    /// The wheel goes to the remote desktop as wheel clicks: a line of a mouse wheel each,
    /// or ten points of a trackpad's scroll.
    func wheel(_ e: NSEvent) {
        guard canSendInput, let p = remotePoint(e), let c = client else { return }
        if e.phase == .began { wheelX = 0; wheelY = 0 }
        let factor: CGFloat = e.hasPreciseScrollingDeltas ? 0.1 : 1
        wheelY += e.scrollingDeltaY * factor
        wheelX += e.scrollingDeltaX * factor
        lastPointer = p
        var clicks = 0
        func click(_ bit: Int32) {
            c.pointerAt(x: p.x, y: p.y, buttons: buttons | bit)
            c.pointerAt(x: p.x, y: p.y, buttons: buttons)
            clicks += 1
        }
        // At most a screenful of clicks per event; a fling past that is dropped, not queued.
        while wheelY >= 1 && clicks < 10 { click(8); wheelY -= 1 }
        while wheelY <= -1 && clicks < 10 { click(16); wheelY += 1 }
        while wheelX >= 1 && clicks < 10 { click(32); wheelX -= 1 }
        while wheelX <= -1 && clicks < 10 { click(64); wheelX += 1 }
        if clicks >= 10 { wheelX = 0; wheelY = 0 }
    }

    // MARK: - Keyboard

    /// ⌘W is claimed here only when Settings gives it to the session; everything else stays
    /// with the menus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !RDPNSView.commandWClosesTab, canSendInput, event.type == .keyDown,
           window?.firstResponder === self,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w",
           serverIsMac || RDPNSView.redirectedCommandHeld(event.modifierFlags) {
            // Command is already down on the server, as Ctrl or as Command: flagsChanged.
            client?.key(0x77, down: true)
            client?.key(0x77, down: false)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Modifiers as keys of their own. Command reaches a Mac as Command; anywhere else it
    /// stands in for Ctrl, both Command keys or the one chosen in Settings, as in RDP.
    override func flagsChanged(with event: NSEvent) {
        guard canSendInput else { return }
        // Before Ctrl or Command, not only before the V: the server needs a moment for it.
        sendPasteboardIfChanged()
        let flags = event.modifierFlags
        let ctrl = flags.contains(.control) || (!serverIsMac && RDPNSView.redirectedCommandHeld(flags))
        send(&sentCtrl, ctrl, Keysym.controlL)
        send(&sentShift, flags.contains(.shift), Keysym.shiftL)
        send(&sentAlt, flags.contains(.option), Keysym.altL)
        send(&sentSuper, serverIsMac && flags.contains(.command), Keysym.superL)
    }

    private func send(_ state: inout Bool, _ wanted: Bool, _ keysym: UInt32) {
        guard state != wanted else { return }
        client?.key(keysym, down: wanted)
        state = wanted
    }

    override func keyDown(with e: NSEvent) { handleKey(e, down: true) }
    override func keyUp(with e: NSEvent) { handleKey(e, down: false) }

    private func handleKey(_ e: NSEvent, down: Bool) {
        guard canSendInput else { return }
        guard down else {
            if let keysym = pressedKeys.removeValue(forKey: e.keyCode) { client?.key(keysym, down: false) }
            return
        }
        sendPasteboardIfChanged()
        let flags = e.modifierFlags
        let commandToServer = serverIsMac ? flags.contains(.command) : RDPNSView.redirectedCommandHeld(flags)
        // A Command key that stays with the Mac: whatever reaches us with it held was not a
        // menu shortcut, and typing the bare letter would be wrong.
        if flags.contains(.command), !commandToServer { return }
        let ctrlHeld = flags.contains(.control) || (!serverIsMac && commandToServer)
        // Ctrl+Option+Delete is the Mac spelling of Ctrl+Alt+Del, as in RDP: the Mac's Delete
        // is the PC's Backspace. Ctrl is already down on the server; Alt may not be, after a
        // character Option composed let go of it.
        if e.keyCode == 51, ctrlHeld, flags.contains(.option) {
            if !sentAlt { client?.key(Keysym.altL, down: true) }
            client?.key(Keysym.delete, down: true)
            client?.key(Keysym.delete, down: false)
            if !sentAlt { client?.key(Keysym.altL, down: false) }
            return
        }
        let keysym: UInt32
        if let special = Self.keysym(forKeyCode: e.keyCode) {
            keysym = special
        } else {
            // A shortcut goes by the key's own character (Ctrl+C, Command+C toward a Mac);
            // typing by the character the layout produces, Option included.
            let shortcut = ctrlHeld || (serverIsMac && flags.contains(.command))
            let chars = shortcut ? e.charactersIgnoringModifiers : e.characters
            // Empty: a dead key, whose character comes with the next press.
            guard let scalar = chars?.unicodeScalars.first, let k = Self.keysym(for: scalar) else { return }
            // A character Option composed goes as itself; Alt held on the server would turn
            // it into a shortcut there. flagsChanged sends Alt again when Option is next
            // pressed; a duplicate release is harmless, a stuck Alt is not.
            if !shortcut, sentAlt, flags.contains(.option), e.characters != e.charactersIgnoringModifiers {
                client?.key(Keysym.altL, down: false)
                sentAlt = false
            }
            keysym = k
        }
        // A press still held (key repeat) is sent again, as keyboards do.
        client?.key(keysym, down: true)
        // While Command is held, AppKit tells of no key that it was let go of: it would stay
        // down on the server.
        if flags.contains(.command) {
            client?.key(keysym, down: false)
        } else {
            pressedKeys[e.keyCode] = keysym
        }
    }

    override func resignFirstResponder() -> Bool {
        releaseInput()
        return super.resignFirstResponder()
    }

    /// Lets go of every key, modifier and button the server still holds down: the tab lost
    /// the keyboard, and their releases would go elsewhere.
    private func releaseInput() {
        guard connected, let c = client else {
            pressedKeys.removeAll()
            sentCtrl = false; sentShift = false; sentAlt = false; sentSuper = false
            buttons = 0
            return
        }
        for keysym in pressedKeys.values { c.key(keysym, down: false) }
        pressedKeys.removeAll()
        if sentCtrl { c.key(Keysym.controlL, down: false); sentCtrl = false }
        if sentShift { c.key(Keysym.shiftL, down: false); sentShift = false }
        if sentAlt { c.key(Keysym.altL, down: false); sentAlt = false }
        if sentSuper { c.key(Keysym.superL, down: false); sentSuper = false }
        if buttons != 0 {
            buttons = 0
            c.pointerAt(x: lastPointer.x, y: lastPointer.y, buttons: 0)
        }
    }

    /// X11 keysyms (keysymdef.h) of the keys sent by name.
    enum Keysym {
        static let shiftL: UInt32 = 0xffe1
        static let controlL: UInt32 = 0xffe3
        static let altL: UInt32 = 0xffe9
        static let superL: UInt32 = 0xffeb
        static let delete: UInt32 = 0xffff
    }

    /// Keys that type no character, by macOS key code.
    static func keysym(forKeyCode code: UInt16) -> UInt32? {
        switch code {
        case 36: return 0xff0d   // Return
        case 76: return 0xff8d   // keypad Enter
        case 51: return 0xff08   // Delete, the PC's Backspace
        case 117: return Keysym.delete  // forward Delete
        case 48: return 0xff09   // Tab
        case 53: return 0xff1b   // Escape
        case 123: return 0xff51  // Left
        case 126: return 0xff52  // Up
        case 124: return 0xff53  // Right
        case 125: return 0xff54  // Down
        case 115: return 0xff50  // Home
        case 119: return 0xff57  // End
        case 116: return 0xff55  // Page Up
        case 121: return 0xff56  // Page Down
        case 114: return 0xff63  // Help, where PC keyboards have Insert
        case 122: return 0xffbe  // F1
        case 120: return 0xffbf  // F2
        case 99: return 0xffc0   // F3
        case 118: return 0xffc1  // F4
        case 96: return 0xffc2   // F5
        case 97: return 0xffc3   // F6
        case 98: return 0xffc4   // F7
        case 100: return 0xffc5  // F8
        case 101: return 0xffc6  // F9
        case 109: return 0xffc7  // F10
        case 103: return 0xffc8  // F11
        case 111: return 0xffc9  // F12
        default: return nil
        }
    }

    /// A character's keysym: Latin-1 as itself, the rest of Unicode as 0x01000000 plus the
    /// code point. nil for control characters and the Mac's function-key characters.
    static func keysym(for scalar: Unicode.Scalar) -> UInt32? {
        let v = scalar.value
        switch v {
        case 0x20...0x7E, 0xA0...0xFF: return v
        case 0xF700...0xF8FF: return nil
        case 0x100...: return 0x0100_0000 | v
        default: return nil
        }
    }
}

/// The scrolled desktop. Its events go to the session view, which owns the connection.
final class VNCDesktopView: NSView {
    weak var owner: VNCNSView?

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A click gives the session the keyboard back, from the search field say: AppKit does
    /// that only for the view clicked, and this one passes the keyboard to its owner.
    private func focusOwner() {
        guard let o = owner, let w = window, w.firstResponder !== o else { return }
        w.makeFirstResponder(o)
    }

    override func mouseDown(with e: NSEvent) { focusOwner(); owner?.mouse(e, press: 1) }
    override func mouseUp(with e: NSEvent) { owner?.mouse(e, release: 1) }
    override func rightMouseDown(with e: NSEvent) { focusOwner(); owner?.mouse(e, press: 4) }
    override func rightMouseUp(with e: NSEvent) { owner?.mouse(e, release: 4) }
    override func otherMouseDown(with e: NSEvent) {
        focusOwner()
        if e.buttonNumber == 2 { owner?.mouse(e, press: 2) }
    }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2 { owner?.mouse(e, release: 2) } }
    override func mouseDragged(with e: NSEvent) { owner?.mouse(e) }
    override func rightMouseDragged(with e: NSEvent) { owner?.mouse(e) }
    override func otherMouseDragged(with e: NSEvent) { owner?.mouse(e) }
    /// The wheel scrolls the remote desktop, never the scroll view around it.
    override func scrollWheel(with e: NSEvent) { owner?.wheel(e) }
}

/// Messages over the desktop, out of the mouse's way.
final class VNCOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension Session {
    /// The tab menu's choice for this tab, else the connection's.
    var vncFitsNow: Bool { vncFits ?? node.vncScaling.fits }
    var vncViewOnlyNow: Bool { vncViewOnly ?? node.vncViewOnly }
}

extension AppModel {
    func setVNCFits(_ session: Session, _ on: Bool) {
        guard let i = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions[i].vncFits = on
    }

    func setVNCViewOnly(_ session: Session, _ on: Bool) {
        guard let i = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions[i].vncViewOnly = on
    }
}

struct VNCContainer: NSViewRepresentable {
    let session: Session
    let isActive: Bool
    var onConnected: () -> Void = {}
    var onDisconnect: () -> Void = {}
    var onEnded: () -> Void = {}

    func makeNSView(context: Context) -> SessionHostView<VNCNSView> {
        let view = VNCNSView(session: session)
        view.onConnected = onConnected
        view.onDisconnect = onDisconnect
        view.onEnded = onEnded
        SessionViews.shared.register(session.id, view)
        view.isActiveTab = isActive
        // Nothing on the server follows the tab's size, so a hidden tab is sized only when
        // it is shown.
        let host = SessionHostView(content: view, hiddenSizing: .whenActive)
        host.isActive = isActive
        SessionFullScreen.register(host, for: session.id)
        return host
    }

    func updateNSView(_ host: SessionHostView<VNCNSView>, context: Context) {
        let view = host.content
        view.ensureStarted()
        view.fits = session.vncFitsNow
        view.viewOnly = session.vncViewOnlyNow
        // A session out in full screen is on screen whichever tab is picked here.
        view.isActiveTab = isActive || host.isLent
        host.isActive = isActive
        if !isActive { WindowKeyboard.takeBack(from: host) } else if !host.isLent { WindowKeyboard.offer(to: view) }
    }

    static func dismantleNSView(_ host: SessionHostView<VNCNSView>, coordinator: ()) {
        host.content.stop()
    }
}

extension NSAlert {
    /// Has Return and Escape both press the first button. By itself it answers to one of them, and
    /// the language decides to which: a button called "Cancel" gets Escape in place of Return.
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
