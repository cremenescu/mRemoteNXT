// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import Network

/// The way back from a disconnected RDP tab, as mRemoteNG has it: a Reconnect button, and a
/// checkbox that waits for the server to take connections again and then reconnects by
/// itself. Settings decides whether the checkbox starts ticked; the tab can change it.
///
/// Waiting means opening a plain TCP connection to the server's RDP port every few seconds.
/// Through an RD Gateway the server cannot be reached that way, so the whole connection is
/// simply tried again, less often.
@MainActor
final class RDPReconnectPanel: NSStackView {
    /// Reconnect the tab. The first argument is whether the new session keeps waiting should
    /// it fail again (the checkbox), so a server that is still booting is waited out; the
    /// second, whether the wait ended by itself rather than with the button.
    var onReconnect: ((_ keepWaiting: Bool, _ automatic: Bool) -> Void)?

    private let host: String
    private let port: Int
    private let viaGateway: Bool
    /// After a restart or shutdown the RDP port can stay open for a few seconds while
    /// Windows goes down; reconnecting into that would only fail. Wait to see it closed.
    private var mustSeeDown: Bool

    private let button = NSButton(title: "", target: nil, action: nil)
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var probe: NWConnection?
    private var finished = false

    private static let probeInterval: TimeInterval = 5
    private static let gatewayInterval: TimeInterval = 15
    private static let probeTimeout: TimeInterval = 4

    init(host: String, port: Int, viaGateway: Bool, serverWentDown: Bool, waiting: Bool) {
        self.host = host
        self.port = port
        self.viaGateway = viaGateway
        self.mustSeeDown = serverWentDown && !viaGateway
        super.init(frame: .zero)
        // White text and controls on the black tab, whatever the system appearance.
        appearance = NSAppearance(named: .darkAqua)
        orientation = .vertical
        alignment = .centerX
        spacing = 10

        checkbox.state = waiting ? .on : .off
        checkbox.target = self
        checkbox.action = #selector(checkboxChanged)
        button.target = self
        button.action = #selector(reconnectNow)
        button.bezelStyle = .rounded
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.alignment = .center
        addArrangedSubview(button)
        addArrangedSubview(checkbox)
        addArrangedSubview(status)
        writeTexts()
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }

    /// Again when the language changes, with the wait going on.
    func writeTexts() {
        button.title = t("RDP.ReconnectNow")
        checkbox.title = t("RDP.ReconnectWhenAvailable")
        status.stringValue = viaGateway
            ? String(format: t("RDP.RetryingThroughGateway"), Int(Self.gatewayInterval))
            : String(format: t("RDP.WaitingForServer"), host)
    }

    /// Stop probing; nothing happens after this. Called when the tab goes away.
    func cancel() {
        finished = true
        timer?.invalidate()
        timer = nil
        probe?.cancel()
        probe = nil
    }

    private var isWaiting: Bool { !finished && checkbox.state == .on }

    @objc private func checkboxChanged() { update() }

    @objc private func reconnectNow() { reconnect(automatic: false) }

    private func reconnect(automatic: Bool) {
        guard !finished else { return }
        let keepWaiting = checkbox.state == .on
        cancel()
        onReconnect?(keepWaiting, automatic)
    }

    private func update() {
        timer?.invalidate()
        timer = nil
        probe?.cancel()
        probe = nil
        status.isHidden = !isWaiting
        scheduleNext()
    }

    private func scheduleNext() {
        guard isWaiting else { return }
        let interval = viaGateway ? Self.gatewayInterval : Self.probeInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard isWaiting else { return }
        if viaGateway { reconnect(automatic: true); return }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        probe = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.probe === connection else { return }
                switch state {
                case .ready: self.probeFinished(up: true)
                case .failed, .waiting: self.probeFinished(up: false)
                default: break
                }
            }
        }
        connection.start(queue: .main)
        // A host that drops packets never answers at all.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.probeTimeout) { [weak self, weak connection] in
            guard let self, let connection, self.probe === connection else { return }
            self.probeFinished(up: false)
        }
    }

    private func probeFinished(up: Bool) {
        probe?.cancel()
        probe = nil
        guard isWaiting else { return }
        if up && !mustSeeDown { reconnect(automatic: true); return }
        if !up { mustSeeDown = false }
        scheduleNext()
    }
}
