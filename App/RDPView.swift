// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine
import Carbon.HIToolbox
import MRNGCore

/// NSView that displays the RDP framebuffer (CGImage in a layer) and sends input.
extension Notification.Name {
    static let mrngSendCAD = Notification.Name("MRNG.SendCtrlAltDel")
}

/// Hosts that turned out to be too old for the graphics pipeline. Kept in the app's own
/// preferences rather than in confCons: mRemoteNG drops attributes it doesn't know at the
/// first save, so anything written there would vanish the moment the file is opened on
/// Windows — and this is a property of the server, not of the connection entry.
enum LegacyGraphicsHosts {
    private static let key = "legacyGraphicsHosts"

    static func contains(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let all = UserDefaults.standard.stringArray(forKey: key) ?? []
        return all.contains(host.lowercased())
    }

    static func add(_ host: String) {
        guard !host.isEmpty else { return }
        var all = UserDefaults.standard.stringArray(forKey: key) ?? []
        let h = host.lowercased()
        guard !all.contains(h) else { return }
        all.append(h)
        UserDefaults.standard.set(all, forKey: key)
    }
}

final class RDPNSView: NSView, RDPClientDelegate, SessionPreviewing {
    private var client: RDPClient?
    private var desktop = CGSize(width: 1280, height: 800)
    private var statusLayer: CATextLayer?
    /// What stands there, to be written again when the language changes.
    private var statusText: (() -> String)?
    private var languageNews: AnyCancellable?
    private var didConnectOnce = false
    /// Modifiers as the server last heard them. Tracked apart from the Mac's flags because
    /// they don't map one to one: a Command key can be Ctrl or Win, Option can be kept away
    /// from Alt, and Alt is let go while a composed character goes out.
    private var keys = CommandKeyTracker()
    /// True while the session can take input: key equivalents are claimed only then, so a
    /// tab whose connection failed or is waiting for the server leaves them to the menus.
    private var connected = false
    /// Window and app notifications that take the keyboard away from the session.
    private var focusObservers: [NSObjectProtocol] = []
    private var cadObserver: NSObjectProtocol?
    /// Called when the session is on, and again each time one that dropped is back.
    var onConnected: (() -> Void)?
    /// Called when the connection dropped and is being made again by itself.
    var onReconnecting: (() -> Void)?
    /// Being made again; a picture says that it worked (see RDPCore's onReconnecting).
    private var reconnecting = false
    /// Called on disconnect AFTER a successful connection (not on connect failure).
    var onDisconnect: (() -> Void)?
    /// Called whenever the session stops, failed connections included: the tab is dead.
    var onEnded: (() -> Void)?
    /// Asks the app layer to reconnect this tab (used after learning that the server
    /// needs the legacy graphics path), with the servers let through without TLS so far.
    var onNeedsReconnect: ((_ allowedWithoutTLS: Set<String>) -> Void)?
    /// Reconnects this tab from its disconnected screen; the argument is whether the new
    /// session keeps waiting for the server (the panel's checkbox).
    var onReconnect: ((_ keepWaiting: Bool, _ automatic: Bool) -> Void)?
    /// Reconnect button and "reconnect when available" checkbox, once the session has ended.
    private var reconnectPanel: RDPReconnectPanel?

    private let session: Session
    private var didStart = false
    /// True when the session was told which keyboard layout we use, which is the only
    /// condition under which sending key positions instead of characters is safe.
    private var layoutAnnounced = false
    /// The Windows layout announced, and whether the Mac layout matches it key for key.
    /// When it only comes close, typing goes by character rather than by position.
    private var announcedKLID: UInt32?
    private var layoutExact = false
    /// Keys whose press already went out as a complete keystroke (see typeOnWindowsLayout);
    /// their release has nothing left to send.
    private var tappedKeys = Set<UInt16>()
    /// For the connection info window.
    private(set) var framesShown = 0
    private(set) var connectedAt: Date?
    /// The Mac input source and what was announced for it; nil = typing goes as characters.
    private(set) var layoutSummary: String?

    func connectionStats() -> [String: NSNumber]? { client?.connectionStats() }

    func previewImage() -> CGImage? {
        // Only ever a frame set in didUpdate, but the layer is AppKit's: check before casting.
        guard let contents = layer?.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return nil }
        return (contents as! CGImage)
    }

    /// Shown once over the first frame when the keyboard layout could not be matched exactly.
    private var keyboardNotice: String?
    private var noticeLayer: CALayer?

    init(session: Session) {
        self.session = session
        allowedWithoutTLS = session.rdpAllowedWithoutTLS
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        let host = session.node.hostname
        showStatus(String(format: t("VNC.Connecting"), host))
        languageNews = LanguageManager.shared.objectWillChange.sink { [weak self] in
            self?.writeStatus()
            self?.reconnectPanel?.writeTexts()
            self?.layoutReconnectPanel()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }

    deinit {
        client?.stop()
        if let obs = cadObserver { NotificationCenter.default.removeObserver(obs) }
        focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }
    func stop() {
        stopped = true
        dismissTrustQuestion()
        // The tab is going away: no more probing for the server, and no reconnect after it.
        reconnectPanel?.cancel()
        client?.stop()
    }
    /// Set once the session is closed: an answer about the server arriving after that is ignored.
    private var stopped = false
    /// The question on screen about the certificate, or about a server without one, so a closed
    /// session can take it down.
    private weak var trustAlert: NSAlert?
    /// Servers without TLS let through with Connect Once ("host:port"). A session that
    /// reconnects by itself meets the same one again, and it is not asked about twice.
    private var allowedWithoutTLS: Set<String>

    private func dismissTrustQuestion() {
        guard let sheet = trustAlert?.window, let parent = sheet.sheetParent else { return }
        parent.endSheet(sheet, returnCode: .cancel)
    }

    private var resizeWork: DispatchWorkItem?

    // Connect only after the view has a real size -> RDP resolution = tab pixels (Retina-aware).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
        focusObservers = []
        if let w = window {
            // Keys held while the window or the app goes to the background never see their
            // release here: ⌘Tab, Spotlight, a click in another window.
            let center = NotificationCenter.default
            focusObservers = [
                center.addObserver(forName: NSWindow.didResignKeyNotification, object: w,
                                   queue: .main) { [weak self] _ in self?.releaseInput() },
                center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                   queue: .main) { [weak self] _ in self?.releaseInput() },
            ]
        }
        startIfNeeded()
    }

    /// Connecting is gated on the view having a real size, and a view can be handed one
    /// long after it was created — the last restored tab is laid out once, at zero size,
    /// with nothing changing afterwards to lay it out again, so it would sit black forever.
    /// Every path that can give it a size ends up here.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        startIfNeeded()
    }

    /// Called from the SwiftUI container on every update, so selecting a tab that never got
    /// off the ground is enough to start it.
    func ensureStarted() { startIfNeeded() }

    // MARK: - Remote pointer
    //
    // The desktop image never contains the pointer — the server sends its shape separately
    // and expects the client to draw it. Until this was wired up the Mac arrow stayed an
    // arrow over everything: no resize arrows on a window edge, no I-beam over text, no
    // drag feedback in Explorer.

    /// Cursor the remote asked for, nil = the system arrow.
    private var remoteCursor: NSCursor?

    /// Whether this session's tab is the one on screen.
    ///
    /// Every open session stays alive in a ZStack, the hidden ones at opacity zero, and a
    /// tracking area takes no notice of opacity. So every hidden desktop kept its own area
    /// over the same rectangle and kept setting the cursor: when a Windows box in a
    /// background tab hid its pointer — a locked screen, a video, a console that hides it
    /// while typing — the transparent cursor went up over whichever tab was actually
    /// showing, and the mouse vanished there. Hidden tabs also forwarded every mouse move
    /// to their servers. Only the active tab owns a tracking area now.
    var isActiveTab = false {
        didSet {
            guard isActiveTab != oldValue else { return }
            updateTrackingAreas()
            // Leaving: if the pointer still wears this session's shape, hand back the arrow
            // — the tab now on screen sets its own on its first update. Only our own shape is
            // touched, so a tab that became active before this one went inactive keeps its.
            if !isActiveTab, let mine = remoteCursor, NSCursor.current === mine {
                NSCursor.arrow.set()
            }
        }
    }

    /// AppKit asks for the cursor through the tracking machinery, so a change only takes
    /// effect once the rects are rebuilt.
    override func resetCursorRects() {
        if isActiveTab, let c = remoteCursor {
            addCursorRect(bounds, cursor: c)
        } else {
            super.resetCursorRects()
        }
    }

    /// Belt and braces: while the pointer is already inside the view AppKit sends this
    /// instead of rebuilding the rects.
    override func cursorUpdate(with event: NSEvent) {
        guard isActiveTab else { return }
        if let c = remoteCursor { c.set() } else { super.cursorUpdate(with: event) }
    }

    private func applyCursor(_ cursor: NSCursor?) {
        remoteCursor = cursor
        applyCursorIfInside()
    }

    /// Put the remote cursor on screen when the pointer is already over this view.
    ///
    /// AppKit only asks through cursorUpdate(with:) when the pointer crosses into the
    /// tracking area. It never asks for a pointer that is already sitting inside one — and
    /// this view rebuilds its tracking area on every layout, which is every frame. So a
    /// session that connects under a motionless pointer, or a tab brought to the front
    /// under it, kept the plain arrow until the mouse was nudged.
    ///
    /// Deliberately no invalidateCursorRects: it used to run on every shape change and,
    /// mid-drag, rebuilding the window's cursor rects interferes with the drag itself.
    private func applyCursorIfInside() {
        guard isActiveTab, let w = window, w.isKeyWindow,
              bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
        else { return }
        let wanted = remoteCursor ?? .arrow
        // Called from every layout pass, so don't churn when it is already right.
        guard NSCursor.current !== wanted else { return }
        wanted.set()
    }

    override func mouseEntered(with event: NSEvent) { applyCursorIfInside() }
    override func layout() {
        super.layout()
        if !didStart { startIfNeeded() } else { scheduleResize() }
        layoutNotice()
        layoutReconnectPanel()
    }

    /// Read straight from the defaults rather than threaded down through the view tree:
    /// the value is consulted once per connection, and Preferences writes to the same key.
    static var scancodeTypingEnabled: Bool {
        UserDefaults.standard.object(forKey: "rdpScancodeTyping") as? Bool ?? true
    }

    /// What to tell the user about the layout announced for this session; nil = nothing.
    static func notice(for layout: KeyboardLayoutID.Resolution) -> String? {
        switch layout.match {
        case .exact?: return nil
        case .closest?: return String(format: t("Keyboard.Closest"), layout.name)
        case nil: return String(format: t("Keyboard.Unknown"), layout.name)
        }
    }

    /// Off: Option only ever types what the Mac layout puts on it, and the server never
    /// sees Alt from it.
    static var optionSendsAlt: Bool {
        UserDefaults.standard.object(forKey: "rdpOptionSendsAlt") as? Bool ?? true
    }

    /// Off: ⌘W in a session is Ctrl+W for Windows rather than the menu's Close Tab.
    static var commandWClosesTab: Bool {
        UserDefaults.standard.object(forKey: "commandWClosesTab") as? Bool ?? true
    }

    /// What each Command key does, and the other keyboard settings, read from the defaults
    /// per event, so a change applies at once.
    static var commandKeySettings: CommandKeySettings {
        let d = UserDefaults.standard
        let roles = CommandKeySettings.roles(left: d.string(forKey: "rdpLeftCommand"),
                                             right: d.string(forKey: "rdpRightCommand"),
                                             commandAsCtrl: d.string(forKey: "rdpCommandAsCtrl"))
        return CommandKeySettings(left: roles.left, right: roles.right,
                                  optionSendsAlt: optionSendsAlt,
                                  commandWClosesTab: commandWClosesTab,
                                  commandQQuits: d.object(forKey: "commandQQuits") as? Bool ?? true,
                                  loneLeftCommandOpensStart: d.bool(forKey: "rdpLoneCommandStart"),
                                  winOnlyInFullScreen: d.bool(forKey: "rdpWinOnlyInFullScreen"))
    }

    /// The modifier keys held in `flags`. The device-dependent bits tell the two Command keys
    /// apart (NX_DEVICELCMDKEYMASK and NX_DEVICERCMDKEYMASK in IOKit's event headers); an
    /// event that carries neither counts as the left one.
    static func held(_ flags: NSEvent.ModifierFlags) -> HeldModifiers {
        let command = flags.contains(.command)
        let right = command && flags.rawValue & 0x10 != 0
        let left = command && (flags.rawValue & 0x08 != 0 || !right)
        return HeldModifiers(control: flags.contains(.control), shift: flags.contains(.shift),
                             option: flags.contains(.option), leftCommand: left, rightCommand: right)
    }

    /// Whether the Command key held in `flags` is one set to Ctrl. For VNC, where a Command
    /// key set to Win acts as one set to Mac.
    static func redirectedCommandHeld(_ flags: NSEvent.ModifierFlags) -> Bool {
        let h = held(flags)
        let s = commandKeySettings
        return (h.leftCommand && s.left == .ctrl) || (h.rightCommand && s.right == .ctrl)
    }

    /// How the remote desktop is sized, from the connection's Resolution attribute.
    private enum Sizing {
        /// The tab's size, followed as the window changes when `follows`.
        case fit(follows: Bool)
        /// A size settled at connect time and kept; the image is scaled into the tab.
        case fixed(w: Int, h: Int)
        /// The tab's size at connect time, kept and scaled afterwards (mRemoteNG's SmartSize).
        case smart
    }

    private lazy var sizing: Sizing = {
        let r = session.node.resolution
        switch r {
        case "SmartSize":
            return .smart
        case "Fullscreen":
            // What mstsc would take for the whole screen: the screen's pixels, 1:1 in full
            // screen, where the session goes by itself as it opens (SessionFullScreen). Shown
            // scaled once it is brought back to its tab.
            let screen = window?.screen ?? NSScreen.main
            let s = screen?.backingScaleFactor ?? 2
            let f = screen?.frame.size ?? CGSize(width: 1920, height: 1080)
            return .fixed(w: Int(f.width * s), h: Int(f.height * s))
        default:
            if r.hasPrefix("Res"), let x = r.firstIndex(of: "x"),
               let w = Int(r[r.index(r.startIndex, offsetBy: 3)..<x]),
               let h = Int(r[r.index(after: x)...]) {
                return .fixed(w: w, h: h)
            }
            return .fit(follows: session.node.automaticResize)
        }
    }()

    /// Off: the session runs at the tab's size in points rather than in Retina pixels —
    /// half the pixels to send, with everything on the remote drawn larger.
    static var optimizeForRetina: Bool {
        UserDefaults.standard.object(forKey: "rdpOptimizeForRetina") as? Bool ?? true
    }

    /// Desired RDP desktop size in pixels, based on current bounds and the sizing.
    private func targetPixels() -> (w: Int, h: Int, scalePct: Int) {
        if case .fixed(let fw, let fh) = sizing {
            return (max(640, min(8192, fw - fw % 2)), max(480, min(8192, fh - fh % 2)), 100)
        }
        let scale = Self.optimizeForRetina ? (window?.backingScaleFactor ?? 2.0) : 1.0
        var w = Int((bounds.width * scale).rounded())
        var h = Int((bounds.height * scale).rounded())
        w -= w % 2; h -= h % 2
        w = max(640, min(3840, w))
        h = max(480, min(2160, h))
        return (w, h, Int(scale * 100))
    }

    /// How the image is resampled when it is drawn at another size than it arrived in.
    static func applyInterpolation(to layer: CALayer?) {
        let mode = UserDefaults.standard.string(forKey: "rdpInterpolation") ?? "automatic"
        switch mode {
        case "sharp":
            layer?.magnificationFilter = .nearest
            layer?.minificationFilter = .nearest
        case "smooth":
            layer?.magnificationFilter = .linear
            layer?.minificationFilter = .trilinear
        default:
            layer?.magnificationFilter = .linear
            layer?.minificationFilter = .linear
        }
    }

    private func startIfNeeded() {
        guard !didStart, window != nil, bounds.width > 100, bounds.height > 100 else { return }
        didStart = true
        Self.applyInterpolation(to: layer)

        let t = targetPixels()
        desktop = CGSize(width: t.w, height: t.h)

        let node = session.node
        var user = session.username
        var domain = session.domain
        if domain.isEmpty, let r = user.range(of: "\\") {
            domain = String(user[..<r.lowerBound])
            user = String(user[r.upperBound...])
        }

        let c = RDPClient(host: node.hostname, port: Int32(node.port),
                          username: user, domain: domain,
                          password: session.password,
                          width: Int32(t.w), height: Int32(t.h), scale: Int32(t.scalePct),
                          sharedFolder: {
                              // Two independent switches: the connection's own
                              // RedirectDiskDrives (native mRemoteNG attribute, inheritable)
                              // decides WHETHER, the Settings folder decides WHAT. Either one
                              // unset means nothing is shared with this session.
                              guard node.redirectDiskDrives else { return nil }
                              // Per-connection folder (inheritable, so it can be set once on a
                              // parent folder) wins; the Settings one is the fallback.
                              let own = node.redirectDiskDrivesCustom
                              if !own.isEmpty { return own }
                              let p = UserDefaults.standard.string(forKey: "sharedFolderPath") ?? ""
                              return p.isEmpty ? nil : p
                          }(),
                          useLegacyGraphics: LegacyGraphicsHosts.contains(node.hostname))
        c.delegate = self
        applyGateway(to: c, user: user, domain: domain)
        c.setSound(node.redirectSound)
        c.setNewerGraphics(UserDefaults.standard.bool(forKey: "rdpNewerGraphics"))
        // Announce the layout before connecting: it travels in the client info PDU, and
        // without it the server resolves key positions through whatever layout the session
        // happens to be configured with.
        if RDPNSView.scancodeTypingEnabled {
            let layout = KeyboardLayoutID.current()
            if let klid = layout.klid {
                c.setKeyboardLayout(klid)
                layoutAnnounced = true
                announcedKLID = klid
                layoutExact = layout.match == .exact
                layoutSummary = layout.name + " → " + String(format: "0x%08X", klid)
            }
            keyboardNotice = Self.notice(for: layout)
        }
        client = c
        c.start()

        // Observe Ctrl+Alt+Del requests for this session.
        let sessionID = session.id
        cadObserver = NotificationCenter.default.addObserver(
            forName: .mrngSendCAD, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as? UUID) == sessionID else { return }
            self.sendCtrlAltDel()
        }
    }

    /// The connection's RD Gateway, if it has one. The attributes are mRemoteNG's, so a file
    /// set up on Windows connects the same way here.
    private func applyGateway(to c: RDPClient, user: String, domain: String) {
        let node = session.node
        let usage = node.gatewayUsageMethod
        guard node.hasGateway else { return }
        let (host, port) = RDPFile.splitHostPort(node.gatewayHostname, defaultPort: 443)
        let same = node.gatewayUseConnectionCredentials == "Yes"
        var gwUser = same ? user : session.gatewayUsername
        var gwDomain = same ? domain : session.gatewayDomain
        if gwDomain.isEmpty, let r = gwUser.range(of: "\\") {
            gwDomain = String(gwUser[..<r.lowerBound])
            gwUser = String(gwUser[r.upperBound...])
        }
        c.setGatewayHost(host, port: Int32(port), usage: usage == "Detect" ? 2 : 1,
                         sameCredentials: same, username: gwUser, domain: gwDomain,
                         password: same ? session.password : session.gatewayPassword)
    }

    /// Sends the Ctrl+Alt+Del sequence to the RDP session.
    func sendCtrlAltDel() {
        let ctrl = RDPSpecialKey.keyControl.rawValue
        let alt = RDPSpecialKey.keyAlt.rawValue
        let del = RDPSpecialKey.keyDelete.rawValue
        client?.keySpecial(ctrl, down: true)
        client?.keySpecial(alt, down: true)
        client?.keySpecial(del, down: true)
        client?.keySpecial(del, down: false)
        client?.keySpecial(alt, down: false)
        client?.keySpecial(ctrl, down: false)
    }

    /// Sends a new resolution to the server (debounced) when the window resizes.
    private func scheduleResize() {
        // Only a desktop that follows the window is resized; the others are scaled.
        guard case .fit(follows: true) = sizing else { return }
        guard didStart, window != nil, bounds.width > 100, bounds.height > 100 else { return }
        let t = targetPixels()
        guard t.w != Int(desktop.width) || t.h != Int(desktop.height) else { return }
        resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.desktop = CGSize(width: t.w, height: t.h)
            self.client?.resize(toWidth: Int32(t.w), height: Int32(t.h), scale: Int32(t.scalePct))
        }
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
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
        tl.zPosition = 100
        // Room for a reason and FreeRDP's code under it.
        let lines = max(1, text.components(separatedBy: "\n").count) + (text.count > 90 ? 1 : 0)
        let h: CGFloat = CGFloat(lines) * 19 + 12
        tl.frame = CGRect(x: 0, y: bounds.midY - h / 2, width: max(1, bounds.width), height: h)
        if statusLayer == nil { layer?.addSublayer(tl); statusLayer = tl }
    }
    private func clearStatus() { statusLayer?.removeFromSuperlayer(); statusLayer = nil; statusText = nil }

    /// A strip across the top of the desktop that goes away by itself. It sits over the
    /// remote image rather than taking room from it, so the desktop size never changes for
    /// the sake of a message.
    private func showNotice(_ text: String) {
        noticeLayer?.removeFromSuperlayer()
        let strip = CALayer()
        strip.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        strip.zPosition = 101
        let label = CATextLayer()
        label.string = text
        label.fontSize = 13
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        label.isWrapped = true
        label.contentsScale = window?.backingScaleFactor ?? 2
        strip.addSublayer(label)
        layer?.addSublayer(strip)
        noticeLayer = strip
        layoutNotice()
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self, weak strip] in
            guard let self, let strip, self.noticeLayer === strip else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.4)
            CATransaction.setCompletionBlock { strip.removeFromSuperlayer() }
            strip.opacity = 0
            CATransaction.commit()
            self.noticeLayer = nil
        }
    }

    private func layoutNotice() {
        guard let strip = noticeLayer, let label = strip.sublayers?.first else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let h: CGFloat = 46
        strip.frame = CGRect(x: 0, y: bounds.height - h, width: max(1, bounds.width), height: h)
        label.frame = strip.bounds.insetBy(dx: 16, dy: 6)
        CATransaction.commit()
    }

    // MARK: - RDPClientDelegate

    func rdpClient(_ client: RDPClient, didConnectWithWidth width: Int32, height: Int32) {
        desktop = CGSize(width: Int(width), height: Int(height))
        didConnectOnce = true
        connected = true
        connectedAt = Date()
        onConnected?()
    }

    func rdpClient(_ client: RDPClient, didUpdate image: CGImage) {
        // A session that comes back after an automatic reconnect gets no didConnect (FreeRDP
        // doesn't run PostConnect again): its next picture is what says it is back.
        if didConnectOnce { connected = true }
        clearStatus()
        if reconnecting {
            reconnecting = false
            onConnected?()
        }
        layer?.contents = image
        framesShown &+= 1
        if let notice = keyboardNotice {
            keyboardNotice = nil
            showNotice(notice)
        }
    }

    func rdpClient(_ client: RDPClient, didUpdateCursor image: CGImage, hotSpot: CGPoint) {
        // The image is in remote pixels, which are backing pixels here (the desktop is
        // requested at the tab's pixel size), so points = pixels / backing scale. Without
        // dividing, every cursor would be drawn at twice its size on a Retina display.
        let scale = window?.backingScaleFactor ?? 2.0
        let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard size.width > 0, size.height > 0 else { return }
        let nsImage = NSImage(cgImage: image, size: size)
        let hot = NSPoint(x: hotSpot.x / scale, y: hotSpot.y / scale)
        applyCursor(NSCursor(image: nsImage, hotSpot: hot))
    }

    func rdpClientDidHideCursor(_ client: RDPClient) {
        // A fully transparent cursor rather than NSCursor.hide(), which is a global
        // counter: one unbalanced call and the pointer stays gone across the whole app.
        let blank = NSImage(size: NSSize(width: 1, height: 1))
        blank.lockFocus()
        NSColor.clear.set()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: 1, height: 1))
        blank.unlockFocus()
        applyCursor(NSCursor(image: blank, hotSpot: .zero))
    }

    func rdpClientDidResetCursor(_ client: RDPClient) {
        applyCursor(nil)
    }

    /// A notice or terms of use from the RD Gateway, as a sheet on this window. The tab
    /// may not be the one on screen, so the title names the connection.
    func rdpClient(_ client: RDPClient, gatewayMessage message: String,
                   consentRequired: Bool, reply: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(format: t("Gateway.MessageTitle"), session.node.name)
        alert.informativeText = message
        if consentRequired {
            alert.addButton(withTitle: t("Gateway.Accept"))
            alert.addButton(withTitle: t("Gateway.Decline"))
        } else {
            alert.addButton(withTitle: t("Gateway.OK"))
        }
        guard let window else {
            reply(alert.runModal() == .alertFirstButtonReturn)
            return
        }
        alert.beginSheetModal(for: window) { reply($0 == .alertFirstButtonReturn) }
    }

    /// The TLS certificate of the server or its RD Gateway. Trusted by the system or the same
    /// as last time: go on. Otherwise ask (or refuse, under the strict policy) — see
    /// RDPCertificateTrust for the order of the checks.
    func rdpClient(_ client: RDPClient, verifyCertificatePEM pem: String, host: String,
                   port: Int32, isGateway: Bool, reply: @escaping (Bool) -> Void) {
        let node = session.node
        let policy = trustPolicy
        // The system evaluation can block on the network (fetching a missing intermediate),
        // so it runs off the main thread; only the sheet comes back here.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let verdict = RDPCertificateTrust.evaluate(pem: pem, host: host, port: Int(port),
                                                       policy: policy,
                                                       store: RDPCertificateTrust.DefaultsStore.shared)
            DispatchQueue.main.async {
                guard let self, !self.stopped else { reply(false); return }
                self.presentCertificateVerdict(verdict, policy: policy, node: node, host: host, port: port,
                                               isGateway: isGateway, reply: reply)
            }
        }
    }

    /// What Settings and the connection say about a server this Mac cannot verify.
    private var trustPolicy: RDPCertificateTrust.Policy {
        RDPCertificateTrust.effectivePolicy(
            appPolicy: RDPCertificateTrust.Policy(
                rawValue: UserDefaults.standard.string(forKey: "rdpServerVerification") ?? "") ?? .ask,
            authenticationLevel: session.node.rdpAuthenticationLevel)
    }

    private func presentCertificateVerdict(_ verdict: RDPCertificateTrust.Verdict,
                                           policy: RDPCertificateTrust.Policy, node: MRNGNode,
                                           host: String, port: Int32, isGateway: Bool,
                                           reply: @escaping (Bool) -> Void) {
        let store = RDPCertificateTrust.DefaultsStore.shared
        let storeKey = RDPCertificateTrust.storeKey(host: host, port: Int(port))
        // A gateway is always reached over TLS: only the servers are held to it.
        let keepCertificate = {
            guard !isGateway else { return }
            RDPServerTrust.keepCertificate(of: storeKey, policy: policy, certificates: store, servers: .rdp)
        }
        let info: RDPCertificateTrust.CertificateInfo
        let previous: String?
        switch verdict {
        case .accept: keepCertificate(); reply(true); return
        case .reject: reply(false); return
        case .askNew(let i): info = i; previous = nil
        case .askChanged(let i, let p): info = i; previous = p
        }

        let alert = NSAlert()
        let target = isGateway ? String(format: t("Cert.GatewayTarget"), host) : host
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        var details = String(format: t("Cert.Details"),
                             info.subject, info.issuer,
                             info.notBefore.map(df.string(from:)) ?? "?",
                             info.notAfter.map(df.string(from:)) ?? "?",
                             info.fingerprint)
        if info.selfSigned { details += "\n\n" + t("Cert.SelfSigned") }
        if let previous {
            // Changed: the dangerous case. Refusing is the default button (Return).
            alert.alertStyle = .critical
            alert.messageText = String(format: t("Cert.ChangedTitle"), target, node.name)
            alert.informativeText = t("Cert.ChangedBody") + "\n\n" + details + "\n\n"
                + String(format: t("Cert.PreviousFingerprint"), previous)
            alert.addButton(withTitle: t("Cert.Cancel"))
            alert.addButton(withTitle: t("Cert.TrustNew"))
        } else {
            alert.alertStyle = .warning
            alert.messageText = String(format: t("Cert.NewTitle"), target, node.name)
            alert.informativeText = t("Cert.NewBody") + "\n\n" + details
            alert.addButton(withTitle: t("Cert.TrustAndRemember"))
            alert.addButton(withTitle: t("Cert.ConnectOnce"))
            alert.addButton(withTitle: t("Cert.Cancel"))
            alert.buttons[2].keyEquivalent = "\u{1b}"
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            // The session was closed while the sheet was up: nothing to trust any more.
            guard let self, !self.stopped else { reply(false); return }
            if previous != nil {
                guard response == .alertSecondButtonReturn else { reply(false); return }
                store.remember(info, for: storeKey)
                keepCertificate()
                reply(true)
            } else {
                switch response {
                case .alertFirstButtonReturn:
                    store.remember(info, for: storeKey)
                    keepCertificate()
                    reply(true)
                case .alertSecondButtonReturn:
                    reply(true)
                default:
                    reply(false)
                }
            }
        }
        guard let window else { finish(alert.runModal()); return }
        trustAlert = alert
        alert.beginSheetModal(for: window, completionHandler: finish)
    }

    /// The server has no TLS, only RDP's old encryption, so there is no certificate to judge
    /// and the password has not been sent yet. See RDPServerTrust for the order of the checks.
    @objc(rdpClient:serverWithoutTLS:port:reply:)
    func rdpClient(_ client: RDPClient, serverWithoutTLS host: String, port: Int32,
                   reply: @escaping (Bool) -> Void) {
        guard !stopped else { reply(false); return }
        let key = RDPCertificateTrust.storeKey(host: host, port: Int(port))
        let verdict = RDPServerTrust.evaluate(
            policy: trustPolicy,
            certificateRemembered: RDPCertificateTrust.DefaultsStore.shared.fingerprint(for: key) != nil,
            remembered: KnownServers.rdp.server(for: key))
        switch verdict {
        case .accept: reply(true)
        case .reject: reply(false)
        case .askNew where allowedWithoutTLS.contains(key): reply(true)
        case .askNew: askAboutServerWithoutTLS(host, key: key, changed: false, reply: reply)
        case .askChanged: askAboutServerWithoutTLS(host, key: key, changed: true, reply: reply)
        }
    }

    /// Whether to go on without TLS, as a sheet on this window. The tab may not be the one on
    /// screen, so the title names the connection. `changed`: the server had a certificate before.
    private func askAboutServerWithoutTLS(_ host: String, key: String, changed: Bool,
                                          reply: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        if changed {
            // The dangerous case: Return does not go on either.
            alert.alertStyle = .critical
            alert.messageText = String(format: t("RDP.NoTLS.ChangedTitle"), host, session.node.name)
            alert.informativeText = t("RDP.NoTLS.ChangedBody")
            alert.addButton(withTitle: t("Cert.Cancel"))
            alert.addButton(withTitle: t("VNC.Trust.ConnectAnyway"))
            alert.cancelWithFirstButton()
        } else {
            alert.alertStyle = .warning
            alert.messageText = String(format: t("RDP.NoTLS.NewTitle"), host, session.node.name)
            alert.informativeText = t("RDP.NoTLS.NewBody")
            alert.addButton(withTitle: t("Cert.TrustAndRemember"))
            alert.addButton(withTitle: t("Cert.ConnectOnce"))
            alert.addButton(withTitle: t("Cert.Cancel"))
            alert.buttons[2].keyEquivalent = "\u{1b}"
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            // The session was closed while the question was up: nobody to sign in any more.
            guard let self, !self.stopped else { reply(false); return }
            switch (response, changed) {
            case (.alertFirstButtonReturn, false), (.alertSecondButtonReturn, true):
                KnownServers.rdp.remember(key, verified: false)
                reply(true)
            case (.alertSecondButtonReturn, false):
                self.allowedWithoutTLS.insert(key)
                reply(true)
            default:
                reply(false)
            }
        }
        guard let window else { finish(alert.runModal()); return }
        trustAlert = alert
        alert.beginSheetModal(for: window, completionHandler: finish)
    }

    /// Explorer copied files: offer them to the Finder. Nothing is transferred until a paste.
    func rdpClient(_ client: RDPClient, didCopy files: [RDPRemoteFile]) {
        RemoteClipboardServer.shared.offer(files, from: client)
    }

    func rdpClientNeedsLegacyGraphics(_ client: RDPClient) {
        let host = session.node.hostname
        guard !LegacyGraphicsHosts.contains(host) else { return }
        LegacyGraphicsHosts.add(host)
        // The pipeline was advertised before the server identified itself, so this
        // connection can't be salvaged — reconnect, which now starts on the legacy path.
        showStatus(t("Status.ReconnectingLegacyGraphics"))
        onNeedsReconnect?(allowedWithoutTLS)
    }

    func rdpClient(_ client: RDPClient, isReconnectingAttempt attempt: Int32) {
        connected = false
        releaseInput()
        let host = session.node.hostname
        showStatus(attempt == 0 ? String(format: t("RDP.Reconnecting"), host)
                                : String(format: t("RDP.ReconnectingAttempt"), host, Int(attempt), 10))
        reconnecting = true
        onReconnecting?()
    }

    func rdpClient(_ client: RDPClient, didDisconnectWithError error: String?, reason: String?) {
        connected = false
        releaseInput()
        dismissTrustQuestion()
        // The explanation first; FreeRDP's own wording, which names the exact code, under it.
        if let reason {
            showStatus(t(reason) + (error.map { "\n" + $0 } ?? ""))
        } else {
            showStatus(error ?? t("RDP.Disconnected"))
        }
        let waiting = offerReconnect(reason: reason)
        onEnded?()
        // Closing the tab on disconnect would also end the wait for the server.
        if didConnectOnce && !waiting { onDisconnect?() }
    }

    // MARK: - Reconnect from the disconnected tab

    /// Endings that were meant (signing out, a session taken over, ended inside Windows, by
    /// an administrator or at the idle limit) or that would only fail again (logon or
    /// certificate refused, a server without TLS refused, no account, no such host, a TLS
    /// setup that failed): waiting for the server and reconnecting would be wrong or loop.
    private static let reasonsNotToWaitFor: Set<String> = [
        "RDP.Reason.SignedOut", "RDP.Reason.DisconnectedInside", "RDP.Reason.TakenOver",
        "RDP.Reason.LoggedOffByAdmin", "RDP.Reason.ByAdmin", "RDP.Reason.IdleTimeout",
        "RDP.Reason.Closed", "RDP.Reason.NoPassword", "RDP.Reason.NoUser",
        "RDP.Reason.BadCredentials", "RDP.Reason.PasswordExpired", "RDP.Reason.AccountBlocked",
        "RDP.Reason.NoRights", "RDP.Reason.Denied", "RDP.Reason.FreshCredentials",
        "RDP.Reason.CertificateRejected", "RDP.Reason.NoTLS", "RDP.Reason.HostNotFound",
        "RDP.Reason.TLS",
    ]

    /// Puts the Reconnect button and the checkbox on the ended tab. Returns whether the tab
    /// is now waiting for the server to reconnect by itself.
    private func offerReconnect(reason: String?) -> Bool {
        guard reconnectPanel == nil, onReconnect != nil else { return false }
        let canWait = reason.map { !Self.reasonsNotToWaitFor.contains($0) } ?? true
        let wanted = session.rdpReconnectWhenAvailable
            ?? (UserDefaults.standard.object(forKey: "rdpReconnectWhenAvailable") as? Bool ?? false)
        let node = session.node
        let panel = RDPReconnectPanel(
            host: node.hostname, port: node.port, viaGateway: node.hasGateway,
            serverWentDown: reason == "RDP.Reason.ServerReboot" || reason == "RDP.Reason.ServerShutdown",
            waiting: wanted && canWait)
        panel.onReconnect = { [weak self] keepWaiting, automatic in self?.onReconnect?(keepWaiting, automatic) }
        addSubview(panel)
        reconnectPanel = panel
        layoutReconnectPanel()
        return wanted && canWait
    }

    private func layoutReconnectPanel() {
        guard let panel = reconnectPanel else { return }
        let size = panel.fittingSize
        let top = (statusLayer?.frame.minY ?? bounds.midY) - 16
        panel.frame = NSRect(x: (bounds.width - size.width) / 2, y: top - size.height,
                             width: size.width, height: size.height).integral
    }

    // MARK: - Coordinates (aspect-fit view -> RDP desktop)

    private func rdpPoint(_ event: NSEvent) -> (Int32, Int32) {
        let p = convert(event.locationInWindow, from: nil)
        let vw = bounds.width, vh = bounds.height
        guard vw > 0, vh > 0, desktop.width > 0, desktop.height > 0 else { return (0, 0) }
        let viewAspect = vw / vh
        let imgAspect = desktop.width / desktop.height
        var drawW = vw, drawH = vh, offX: CGFloat = 0, offY: CGFloat = 0
        if viewAspect > imgAspect { drawW = vh * imgAspect; offX = (vw - drawW) / 2 }
        else { drawH = vw / imgAspect; offY = (vh - drawH) / 2 }
        let nx = (p.x - offX) / drawW
        let ny = 1 - (p.y - offY) / drawH // NSView is bottom-left, RDP is top-left
        let x = Int32((nx * desktop.width).rounded())
        let y = Int32((ny * desktop.height).rounded())
        return (max(0, min(Int32(desktop.width) - 1, x)), max(0, min(Int32(desktop.height) - 1, y)))
    }

    // MARK: - Mouse

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with e: NSEvent)    { let (x, y) = rdpPoint(e); client?.mouseMoveTo(x: x, y: y) }
    override func mouseDragged(with e: NSEvent)  { let (x, y) = rdpPoint(e); client?.mouseMoveTo(x: x, y: y) }
    override func rightMouseDragged(with e: NSEvent) { let (x, y) = rdpPoint(e); client?.mouseMoveTo(x: x, y: y) }
    override func mouseDown(with e: NSEvent)     { clicked(e); let (x, y) = rdpPoint(e); client?.mouseButton(1, down: true, x: x, y: y) }
    override func mouseUp(with e: NSEvent)       { let (x, y) = rdpPoint(e); client?.mouseButton(1, down: false, x: x, y: y) }
    override func rightMouseDown(with e: NSEvent){ clicked(e); let (x, y) = rdpPoint(e); client?.mouseButton(2, down: true, x: x, y: y) }
    override func rightMouseUp(with e: NSEvent)  { let (x, y) = rdpPoint(e); client?.mouseButton(2, down: false, x: x, y: y) }
    override func otherMouseDown(with e: NSEvent){ clicked(e); let (x, y) = rdpPoint(e); client?.mouseButton(3, down: true, x: x, y: y) }
    override func otherMouseUp(with e: NSEvent)  { let (x, y) = rdpPoint(e); client?.mouseButton(3, down: false, x: x, y: y) }
    override func scrollWheel(with e: NSEvent)   { keys.scrolled(); let (x, y) = rdpPoint(e); client?.scrollSteps(Int32(e.deltaY.rounded()), x: x, y: y) }

    // Report mouseMoved even without a pressed button.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // A hidden tab gets none at all — see isActiveTab.
        guard isActiveTab else { return }
        // .cursorUpdate is what makes AppKit ask US for the cursor. Without it the only
        // route is the cursor-rect machinery, which SwiftUI resets underneath a view that
        // redraws every frame — so the remote cursor arrived, was installed, and was
        // immediately replaced by the arrow again.
        let ta = NSTrackingArea(rect: bounds,
                                options: [.activeInKeyWindow, .mouseMoved, .cursorUpdate,
                                          .mouseEnteredAndExited, .inVisibleRect],
                                owner: self, userInfo: nil)
        addTrackingArea(ta)
        // The new area gets no entered/cursorUpdate for a pointer that is already inside it.
        applyCursorIfInside()
    }

    // MARK: - Keyboard

    /// Sends what the modifier tracker decided.
    private func send(_ events: [RemoteKeyEvent]) {
        guard let client else { return }
        for event in events {
            switch event {
            case .modifier(let m, let down):
                let key: RDPSpecialKey
                switch m {
                case .ctrl: key = .keyControl
                case .shift: key = .keyShift
                case .alt: key = .keyAlt
                case .win: key = .keyCommand  // the left Windows key, E0 5B
                }
                client.keySpecial(key.rawValue, down: down)
            case .scancode(let code, let extended, let down):
                client.keyScancode(code, extended: extended, down: down)
            }
        }
    }

    /// Brings the tracker up to date with Settings and with where the session is shown.
    private func refreshKeySettings() {
        keys.settings = Self.commandKeySettings.effective(inFullScreen: SessionFullScreen.isOut(session.id))
    }

    /// The system's counts of key presses and clicks. They move for the keys macOS keeps for
    /// itself as well (⌘Tab, ⌘Space, ⌘⇧4), which never reach the view; reading them needs
    /// no permission.
    private static func inputCounts() -> InputCounts {
        func count(_ type: CGEventType) -> UInt32 {
            CGEventSource.counterForEventType(.hidSystemState, eventType: type)
        }
        return InputCounts(keyDowns: count(.keyDown), leftClicks: count(.leftMouseDown),
                           rightClicks: count(.rightMouseDown), otherClicks: count(.otherMouseDown))
    }

    private func clicked(_ e: NSEvent) {
        // AppKit gives a view the keyboard for a click of the left button only.
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        refreshKeySettings()
        send(keys.click(held: Self.held(e.modifierFlags)))
    }

    /// Lets go of every modifier the server still holds: the session lost the keyboard, and
    /// the releases would go elsewhere.
    private func releaseInput() {
        send(keys.releaseAll())
    }

    override func resignFirstResponder() -> Bool {
        releaseInput()
        return super.resignFirstResponder()
    }

    /// Presses and releases a key that types no character, or the key at that position;
    /// false when there is none to send.
    private func tapKey(_ keyCode: UInt16) -> Bool {
        guard let client else { return false }
        if let special = Self.specialKey(for: keyCode) {
            client.keySpecial(special, down: true)
            client.keySpecial(special, down: false)
        } else if let key = Self.functionKey(for: keyCode) {
            client.keyScancode(key.code, extended: key.extended, down: true)
            client.keyScancode(key.code, extended: key.extended, down: false)
        } else if let code = Self.scancode(for: keyCode) {
            client.keyScancode(code, extended: false, down: true)
            client.keyScancode(code, extended: false, down: false)
        } else {
            return false
        }
        return true
    }

    private static func hasKey(_ keyCode: UInt16) -> Bool {
        specialKey(for: keyCode) != nil || functionKey(for: keyCode) != nil || scancode(for: keyCode) != nil
    }

    /// Key equivalents reach the view before the menu bar. While the session is connected,
    /// a Command key set to Win takes every chord, and one set to Ctrl takes ⌘W and ⌘Q when
    /// Settings gives them to the session; everything else stays with the menus. The press
    /// and the release go out together: AppKit doesn't deliver the key's release while
    /// Command is held.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        refreshKeySettings()
        let plan = keys.keyEquivalent(character: event.charactersIgnoringModifiers,
                                      held: Self.held(event.modifierFlags),
                                      connected: connected, hasKey: Self.hasKey(event.keyCode))
        switch plan {
        case .menu:
            return super.performKeyEquivalent(with: event)
        case .key(let before):
            send(before)
            _ = tapKey(event.keyCode)
            return true
        case .events(let events):
            // A held chord repeats; Alt+F4 once is enough.
            if !event.isARepeat { send(events) }
            return true
        }
    }

    override func keyDown(with e: NSEvent) { handleKey(e, down: true) }
    override func keyUp(with e: NSEvent)   { handleKey(e, down: false) }

    /// Modifier changes (Shift, Ctrl, Option, Command) as the tracker maps them: a Command
    /// key can be Ctrl, Win or the Mac's, as chosen in Settings.
    override func flagsChanged(with event: NSEvent) {
        // Before the paste itself: the server needs a moment to take in what it is offered.
        client?.offerPasteboardIfChanged()
        refreshKeySettings()
        send(keys.modifiersChanged(to: Self.held(event.modifierFlags), keyCode: event.keyCode,
                                   counts: Self.inputCounts()))
    }

    private func handleKey(_ e: NSEvent, down: Bool) {
        let flags = e.modifierFlags
        let optionComposes = flags.contains(.option) && e.characters != e.charactersIgnoringModifiers
        refreshKeySettings()
        // nil: a Command key that belongs to the Mac is held. Whatever reaches us with it
        // was not a menu shortcut, and typing the bare letter would be wrong.
        guard let plan = keys.key(down: down, held: Self.held(flags), composing: optionComposes) else { return }
        send(plan.before)
        let ctrlHeld = keys.ctrlHeld(Self.held(flags))
        // Ctrl+Option+Delete is the Mac spelling of Ctrl+Alt+Del: the Mac's Delete is the PC's
        // Backspace, and the secure attention sequence wants Del. Ctrl is already down on the
        // server; Alt may not be, when Option is kept away from it.
        if e.keyCode == 51, ctrlHeld, flags.contains(.option) {
            if down {
                let alt = RDPSpecialKey.keyAlt.rawValue
                let del = RDPSpecialKey.keyDelete.rawValue
                let altSent = keys.sent.contains(.alt)
                if !altSent { client?.keySpecial(alt, down: true) }
                client?.keySpecial(del, down: true)
                client?.keySpecial(del, down: false)
                if !altSent { client?.keySpecial(alt, down: false) }
            }
            return
        }
        if let special = Self.specialKey(for: e.keyCode) {
            client?.keySpecial(special, down: down)
            return
        }
        // Keys that type no character go by position, with whatever modifiers are held:
        // sent as characters, F1 arrived as U+F704 and Home as U+F729, which Windows can't read.
        // F15 sits where a PC keyboard has Pause. Pause has no scancode of its own: it goes as
        // E1 1D 45, press and release together, as mstsc sends it, and nothing on the release.
        // With Ctrl held it is Break, which the table below gives as E0 46.
        if e.keyCode == 113, !ctrlHeld {
            if down { client?.keyPause() }
            return
        }
        if let key = Self.functionKey(for: e.keyCode) {
            client?.keyScancode(key.code, extended: key.extended, down: down)
            return
        }
        // Shortcuts (Ctrl+C, Cmd+Z, ...) must go out as scancodes: Windows treats a
        // unicode key event as literal text and ignores the held modifiers, so the
        // unicode path types the letter instead of firing the accelerator. Plain
        // typing stays on unicode so any keyboard layout produces the right character
        // without the client and server layouts having to agree.
        if plan.shortcut, let code = Self.scancode(for: e.keyCode) {
            client?.keyScancode(code, extended: false, down: down)
            return
        }
        // Ordinary typing as key positions rather than characters, when the server has
        // been told which layout to read them through. Console applications that read raw
        // input records — powershell.exe is the one that surfaced this — discard key events
        // that carry no virtual key code, which is exactly what a character-only event is;
        // cmd.exe reads in line mode and takes the character, which is why the two disagree.
        //
        // Option is left out of the position path on purpose. macOS composes with Option where
        // Windows composes with AltGr, and Alt plus a position would arrive as a menu
        // accelerator; what Option composes goes by character instead, just below.
        if !down, tappedKeys.remove(e.keyCode) != nil { return }
        // A character the Mac composed with Option, or any character when the layouts only
        // come close: send the keystroke that types it on the Windows layout — AltGr and Shift
        // included — so console programs get a real key rather than a bare character.
        if down, optionComposes || !layoutExact, typeOnWindowsLayout(e) {
            tappedKeys.insert(e.keyCode)
            return
        }
        if layoutAnnounced, layoutExact, !optionComposes, let code = Self.scancode(for: e.keyCode) {
            client?.keyScancode(code, extended: false, down: down)
            return
        }
        // The character the layout actually produces, Option included. This used to read
        // charactersIgnoringModifiers — the key *without* Option applied — so on any layout
        // that reaches for Option to type @ [ ] { }, the remote received the bare letter
        // instead (issue #9, the RDP half of it). Turkish, German, Polish, Spanish and
        // Romanian all do; a US layout almost never does, which is why it went unseen.
        guard let scalar = e.characters?.unicodeScalars.first else {
            // Empty means a dead key: the layout has swallowed this press and will hand
            // over the composed character on the next one. Nothing to send yet.
            return
        }
        // Option is a modifier to macOS and a composition key to the layout, and we cannot
        // have it both ways: flagsChanged has already pressed Alt on the server, so sending
        // `@` with it would arrive as Alt+@ and be read as an accelerator rather than text.
        // The tracker let go of it above, for a key Option composes.
        client?.keyChar(UInt16(scalar.value & 0xFFFF), down: down)
    }

    /// Types the event's character as the key that produces it on the announced Windows
    /// layout. false = no layout, no single character, or the layout has no key for it; the
    /// caller then falls back to sending the character itself.
    private func typeOnWindowsLayout(_ e: NSEvent) -> Bool {
        guard let klid = announcedKLID, let client,
              let chars = e.characters, chars.count == 1, let ch = chars.first,
              let key = WindowsLayouts.key(for: ch, klid: klid) else { return false }
        let shift = RDPSpecialKey.keyShift.rawValue
        // Option may be holding Alt down on the server; AltGr is the right Alt, and a left
        // Alt held with it would turn the keystroke into a menu accelerator.
        send(keys.letGo(.alt))
        let sentShift = keys.sent.contains(.shift)
        let flipShift = key.shift != sentShift
        if flipShift { client.keySpecial(shift, down: key.shift) }
        if key.altGr { client.keyScancode(0x38, extended: true, down: true) }
        client.keyScancode(key.scancode, extended: false, down: true)
        client.keyScancode(key.scancode, extended: false, down: false)
        if key.altGr { client.keyScancode(0x38, extended: true, down: false) }
        if flipShift { client.keySpecial(shift, down: sentShift) }
        return true
    }

    /// macOS virtual keycode -> PC set-1 scancode for the main typing block, by physical
    /// key position. Used for shortcuts, and for all typing once the layout is announced.
    static func scancode(for keyCode: UInt16) -> UInt8? {
        switch keyCode {
        // Letters
        case 0:  return 0x1E  // A
        case 11: return 0x30  // B
        case 8:  return 0x2E  // C
        case 2:  return 0x20  // D
        case 14: return 0x12  // E
        case 3:  return 0x21  // F
        case 5:  return 0x22  // G
        case 4:  return 0x23  // H
        case 34: return 0x17  // I
        case 38: return 0x24  // J
        case 40: return 0x25  // K
        case 37: return 0x26  // L
        case 46: return 0x32  // M
        case 45: return 0x31  // N
        case 31: return 0x18  // O
        case 35: return 0x19  // P
        case 12: return 0x10  // Q
        case 15: return 0x13  // R
        case 1:  return 0x1F  // S
        case 17: return 0x14  // T
        case 32: return 0x16  // U
        case 9:  return 0x2F  // V
        case 13: return 0x11  // W
        case 7:  return 0x2D  // X
        case 16: return 0x15  // Y
        case 6:  return 0x2C  // Z
        // Digit row
        case 29: return 0x0B  // 0
        case 18: return 0x02  // 1
        case 19: return 0x03  // 2
        case 20: return 0x04  // 3
        case 21: return 0x05  // 4
        case 23: return 0x06  // 5
        case 22: return 0x07  // 6
        case 26: return 0x08  // 7
        case 28: return 0x09  // 8
        case 25: return 0x0A  // 9
        // Punctuation
        case 27: return 0x0C  // -
        case 24: return 0x0D  // =
        case 33: return 0x1A  // [
        case 30: return 0x1B  // ]
        case 42: return 0x2B  // \
        case 41: return 0x27  // ;
        case 39: return 0x28  // '
        // The key left of 1 and, on ISO keyboards, the extra one left of Z. macOS hands the
        // latter over as kVK_ANSI_Grave, so on an ISO Mac that keycode is the PC's 102nd key
        // (0x56) and the key left of 1 arrives as kVK_ISO_Section. Read as ANSI, German `<`
        // came out as the dead `^` on the server.
        case 50: return KeyboardLayoutID.keyboardIsISO ? 0x56 : 0x29
        case 10: return 0x29
        case 43: return 0x33  // ,
        case 47: return 0x34  // .
        case 44: return 0x35  // /
        default: return nil
        }
    }

    /// F1–F20, Home, End, Page Up, Page Down and Help (the PC's Insert, where Apple's
    /// keyboards had it), by macOS keycode (HIToolbox's kVK_ constants).
    private static let functionKeyCodes: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,  // F1–F12
        105, 107, 113, 106, 64, 79, 80, 90,                      // F13–F20
        115, 119, 116, 121, 114,                                 // Home, End, PgUp, PgDn, Help
    ]

    /// The set-1 scancode of a key that types no character, from FreeRDP's own table for
    /// Mac keycodes (WinPR). F13 and F15 come out there as Print Screen and Break (E0 46,
    /// what a keyboard sends for Ctrl+Pause), two keys a Mac keyboard doesn't have.
    static func functionKey(for keyCode: UInt16) -> (code: UInt8, extended: Bool)? {
        guard functionKeyCodes.contains(keyCode) else { return nil }
        let sc = RDPClient.scancode(forMacKeyCode: keyCode)
        guard sc & 0xFF != 0 else { return nil }
        return (UInt8(sc & 0xFF), sc & 0x100 != 0)
    }

    static func specialKey(for keyCode: UInt16) -> Int? {
        switch keyCode {
        case 36, 76: return RDPSpecialKey.keyEnter.rawValue
        case 51:     return RDPSpecialKey.keyBackspace.rawValue
        case 117:    return RDPSpecialKey.keyDelete.rawValue
        case 48:     return RDPSpecialKey.keyTab.rawValue
        case 53:     return RDPSpecialKey.keyEscape.rawValue
        case 49:     return RDPSpecialKey.keySpace.rawValue
        case 126:    return RDPSpecialKey.keyUp.rawValue
        case 125:    return RDPSpecialKey.keyDown.rawValue
        case 123:    return RDPSpecialKey.keyLeft.rawValue
        case 124:    return RDPSpecialKey.keyRight.rawValue
        default:     return nil
        }
    }
}

struct RDPContainer: NSViewRepresentable {
    let session: Session
    let isActive: Bool
    var onConnected: () -> Void = {}
    var onReconnecting: () -> Void = {}
    var onDisconnect: () -> Void = {}
    var onEnded: () -> Void = {}
    var onNeedsReconnect: (_ allowedWithoutTLS: Set<String>) -> Void = { _ in }
    var onReconnect: (_ keepWaiting: Bool, _ automatic: Bool) -> Void = { _, _ in }

    func makeNSView(context: Context) -> SessionHostView<RDPNSView> {
        let view = RDPNSView(session: session)
        view.onConnected = onConnected
        view.onReconnecting = onReconnecting
        view.onDisconnect = onDisconnect
        view.onEnded = onEnded
        view.onNeedsReconnect = onNeedsReconnect
        view.onReconnect = onReconnect
        SessionViews.shared.register(session.id, view)
        view.isActiveTab = isActive
        let host = SessionHostView(content: view, hiddenSizing: .whenSettled)
        host.isActive = isActive
        SessionFullScreen.register(host, for: session.id)
        return host
    }

    func updateNSView(_ host: SessionHostView<RDPNSView>, context: Context) {
        let view = host.content
        view.ensureStarted()
        // Only the session on screen may set the cursor or hear the mouse: the tab on screen,
        // or a session out in full screen, whichever tab is picked here.
        view.isActiveTab = isActive || host.isLent
        // The host sizes the desktop view only while it is on screen; tell it which that is.
        host.isActive = isActive
        if isActive, !host.isLent { WindowKeyboard.offer(to: view) }
    }

    static func dismantleNSView(_ host: SessionHostView<RDPNSView>, coordinator: ()) {
        host.content.stop()
    }
}

// MARK: - Keyboard layout

/// The macOS input source, translated to the Windows keyboard layout id the server needs.
///
/// Only consulted when typing is sent as scancodes. A scancode says "the key in this
/// position went down"; the server resolves the position through the layout it believes the
/// session uses, so unless it is told, a Romanian Mac talking to a US-configured Windows
/// produces the US character for that position. Announcing the layout is what makes the
/// scancode path safe.
///
/// Each entry was checked against what the Mac layout actually types (base and Shift level
/// of the main block, read with UCKeyTranslate) and against the Windows layout it names. Only
/// those two levels matter: whatever a layout composes with Option goes out as a character
/// (see handleKey), so the Option level never has to agree.
///
/// `.exact` means every key of those two levels agrees. `.closest` means the letters and
/// digits agree but some punctuation does not; the session gets a notice. A layout whose
/// letters would come out wrong — QWERTY on the Mac where Windows only has QWERTZ, Colemak —
/// is left out on purpose: it falls back to characters, which are always right except in
/// console programs that read raw input.
enum KeyboardLayoutID {
    enum Match { case exact, closest }

    struct Resolution {
        /// The input source as macOS names it, for the notice.
        let name: String
        /// nil = nothing to announce; typing goes out as characters.
        let klid: UInt32?
        let match: Match?
    }

    /// Windows KLIDs: the low word is the LANGID, the high word picks a variant.
    private static let map: [String: (UInt32, Match)] = [
        // US-shaped
        "US": (0x0000_0409, .exact),
        "ABC": (0x0000_0409, .exact),
        "USExtended": (0x0000_0409, .exact),
        "Australian": (0x0000_0409, .exact),
        "Canadian": (0x0000_0409, .exact),            // en-CA types on the US layout
        "Dutch": (0x0000_0409, .exact),               // the Mac one is plain US, not Windows "Dutch"
        "Brazilian": (0x0000_0409, .exact),           // "Brazilian – Legacy": plain US
        "ABC-India": (0x0000_0409, .closest),         // ₹ where US has `
        "USInternational-PC": (0x0002_0409, .exact),
        "Brazilian-Pro": (0x0002_0409, .exact),       // "Brazilian": US with ` ' ^ ~ " as dead keys
        "Dvorak": (0x0001_0409, .exact),
        "DVORAK-QWERTYCMD": (0x0001_0409, .exact),
        "Dvorak-Left": (0x0003_0409, .exact),
        "Dvorak-Right": (0x0004_0409, .exact),
        "Maori": (0x0000_0481, .exact),
        "NewZealand": (0x0000_0481, .closest),
        "Maltese": (0x0000_043A, .closest),
        // British Isles
        "British-PC": (0x0000_0809, .exact),
        "British": (0x0000_0809, .closest),           // Mac swaps " and @
        "Irish": (0x0000_1809, .closest),
        "IrishExtended": (0x0000_1809, .closest),
        "Welsh": (0x0000_0452, .closest),
        // Canada
        "Canadian-CSA": (0x0001_1009, .exact),        // Canadian Multilingual Standard
        "CanadianFrench-PC": (0x0000_1009, .closest), // Canadian French
        // German-speaking
        "German": (0x0000_0407, .exact),
        "German-DIN-2137": (0x0000_0407, .exact),
        "ABC-QWERTZ": (0x0000_0407, .exact),
        "Austrian": (0x0000_0407, .exact),            // Austria has no layout of its own
        "SwissGerman": (0x0000_0807, .exact),
        "SwissFrench": (0x0000_100C, .exact),
        // French-speaking: the Mac AZERTY is the Belgian one, not the French PC one
        "French": (0x0000_080C, .exact),
        "French-numerical": (0x0000_080C, .exact),
        "ABC-AZERTY": (0x0000_080C, .exact),
        "Belgian": (0x0000_080C, .exact),
        "French-PC": (0x0000_040C, .exact),
        // Southern Europe
        "Italian-Pro": (0x0000_0410, .exact),         // shown as "Italian"
        "Spanish-ISO": (0x0000_040A, .exact),         // shown as "Spanish"
        "Spanish": (0x0000_040A, .closest),           // "Spanish – Legacy"
        "LatinAmerican": (0x0000_080A, .exact),
        "Portuguese": (0x0000_0816, .closest),
        "Brazilian-ABNT2": (0x0001_0416, .exact),
        // Nordic
        "Swedish": (0x0000_041D, .exact),
        "Swedish-Pro": (0x0000_041D, .exact),
        "SwedishSami-PC": (0x0000_041D, .exact),
        "Finnish": (0x0000_040B, .exact),
        "FinnishExtended": (0x0002_083B, .exact),
        "FinnishSami-PC": (0x0001_083B, .exact),
        "Danish": (0x0000_0406, .exact),
        "Norwegian": (0x0000_0414, .closest),
        "NorwegianExtended": (0x0000_0414, .closest),
        "NorwegianSami-PC": (0x0000_0414, .closest),
        "Icelandic": (0x0000_040F, .exact),
        "Faroese": (0x0000_0438, .exact),
        // Central and Eastern Europe
        "PolishPro": (0x0000_0415, .exact),           // "Polish" = Polish (Programmers)
        "Polish": (0x0001_0415, .closest),            // "Polish – QWERTZ" = Polish (214)
        "Czech": (0x0000_0405, .exact),
        "Czech-QWERTY": (0x0001_0405, .exact),
        "Slovak": (0x0000_041B, .exact),
        "Slovak-QWERTY": (0x0001_041B, .exact),
        "Hungarian": (0x0000_040E, .exact),
        "Croatian-PC": (0x0000_041A, .exact),         // "Croatian – QWERTZ"
        "Romanian-Standard": (0x0001_0418, .exact),   // ă î â ș ț on [ ] \ ; '
        "Romanian": (0x0001_0418, .closest),          // QWERTY, diacritics elsewhere
        "Albanian": (0x0000_041C, .closest),
        "Estonian": (0x0000_0425, .exact),
        "Lithuanian": (0x0001_0427, .exact),          // ą č ę ė į š ų ū on the digit row
        "Lithuanian-LST1582": (0x0002_0427, .closest),
        "Latvian": (0x0001_0426, .closest),
        // Turkish: plain "Turkish" is F – Legacy on the Mac, Turkish-Standard is F
        "Turkish-Standard": (0x0001_041F, .exact),
        "Turkish": (0x0001_041F, .closest),
        "Turkish-QWERTY-PC": (0x0000_041F, .exact),   // "Turkish Q"
        "Turkish-QWERTY": (0x0000_041F, .closest),    // "Turkish Q – Legacy"
        "Azeri": (0x0000_042C, .exact),
        // Cyrillic
        "RussianWin": (0x0000_0419, .exact),          // "Russian – PC"
        "Russian": (0x0000_0419, .closest),
        "Russian-Phonetic": (0x0002_0419, .exact),
        "Ukrainian-PC": (0x0000_0422, .exact),
        "Ukrainian": (0x0000_0422, .closest),
        "Byelorussian": (0x0000_0423, .exact),
        "Bulgarian": (0x0000_0402, .exact),
        "Bulgarian-Phonetic": (0x0004_0402, .exact),
        "Serbian": (0x0000_0C1A, .exact),
        "Macedonian": (0x0000_042F, .closest),
        "Kazakh": (0x0000_043F, .closest),
        // Other scripts
        "Greek": (0x0000_0408, .exact),
        "GreekPolytonic": (0x0006_0408, .closest),
        "Hebrew-PC": (0x0000_040D, .exact),
        "Hebrew": (0x0000_040D, .closest),
        "ArabicPC": (0x0000_0401, .closest),
        "Arabic": (0x0000_0401, .closest),
        "Persian-ISIRI2901": (0x0005_0429, .exact),
        "Persian": (0x0005_0429, .closest),
        "Georgian-QWERTY": (0x0001_0437, .exact),
        "Thai": (0x0000_041E, .exact),
        "Thai-PattaChote": (0x0001_041E, .exact),
        "Vietnamese": (0x0000_042A, .exact),
    ]

    static func current() -> Resolution {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
        else { return Resolution(name: "?", klid: nil, match: nil) }
        let id = Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String
        var name = id
        if let rawName = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) {
            name = Unmanaged<CFString>.fromOpaque(rawName).takeUnretainedValue() as String
        }
        let prefix = "com.apple.keylayout."
        guard id.hasPrefix(prefix), let hit = map[String(id.dropFirst(prefix.count))] else {
            return Resolution(name: name, klid: nil, match: nil)
        }
        return Resolution(name: name, klid: hit.0, match: hit.1)
    }

    /// Whether the keyboard last typed on has the ISO shape (the extra key left of Z).
    /// macOS reports that key as kVK_ANSI_Grave there and the one left of 1 as
    /// kVK_ISO_Section, so the two keycodes mean different positions on ANSI and ISO.
    static var keyboardIsISO: Bool {
        KBGetLayoutType(Int16(LMGetKbdType())) == UInt32(kKeyboardISO)
    }
}
