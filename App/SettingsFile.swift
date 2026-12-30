// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine
import MRNGCore

/// One setting in the settings file: the attribute it is written as, the page of Settings it
/// is on, and how a value from a file is checked, shown and applied.
@MainActor
struct SettingsFileEntry {
    let element: String
    let attribute: String
    let page: SettingsView.Page
    /// The label of its row in Settings.
    let label: @MainActor () -> String
    /// The value in use, as the file holds it.
    let current: @MainActor () -> String
    /// Why a value from a file cannot be applied on this Mac; nil when it can.
    let problem: @MainActor (String) -> String?
    /// Whether a value that can be applied is the one in use already.
    let isCurrent: @MainActor (String) -> Bool
    /// A value as the import sheet shows it: On, Every 5 min, the name of a theme.
    let shown: @MainActor (String) -> String
    let apply: @MainActor (String) -> Void
}

extension SettingsFileEntry {
    /// A switch, written true or false.
    static func toggle(_ element: String, _ attribute: String, _ page: SettingsView.Page, _ labelKey: String,
                       _ path: ReferenceWritableKeyPath<Preferences, Bool>) -> SettingsFileEntry {
        let prefs = Preferences.shared
        return SettingsFileEntry(
            element: element, attribute: attribute, page: page,
            label: { rowLabel(labelKey) },
            current: { prefs[keyPath: path] ? "true" : "false" },
            problem: { bool($0) == nil ? t("Settings.ImportUnknownValue") : nil },
            isCurrent: { bool($0) == prefs[keyPath: path] },
            shown: { v in
                guard let b = bool(v) else { return v }
                return t(b ? "Settings.ImportOn" : "Settings.ImportOff")
            },
            apply: { v in if let b = bool(v) { prefs[keyPath: path] = b } })
    }

    /// A slider, written as a whole number of points. `range` is the slider's own.
    static func points(_ element: String, _ attribute: String, _ page: SettingsView.Page, _ labelKey: String,
                       _ path: ReferenceWritableKeyPath<Preferences, Double>,
                       _ range: ClosedRange<Double>) -> SettingsFileEntry {
        let prefs = Preferences.shared
        func parse(_ v: String) -> Double? {
            guard let d = Double(v.trimmingCharacters(in: .whitespaces)), range.contains(d) else { return nil }
            return d
        }
        return SettingsFileEntry(
            element: element, attribute: attribute, page: page,
            label: { rowLabel(labelKey) },
            current: { number(prefs[keyPath: path]) },
            problem: { parse($0) == nil ? t("Settings.ImportUnknownValue") : nil },
            isCurrent: { parse($0) == prefs[keyPath: path] },
            shown: { v in parse(v).map { LanguageManager.shared.number(Int($0.rounded())) } ?? v },
            apply: { v in if let d = parse(v) { prefs[keyPath: path] = d } })
    }

    /// A picker over numbers: the values it offers, and what it calls each one.
    static func count(_ element: String, _ attribute: String, _ page: SettingsView.Page, _ labelKey: String,
                      _ path: ReferenceWritableKeyPath<Preferences, Int>, _ values: [Int],
                      _ name: @escaping @MainActor (Int) -> String) -> SettingsFileEntry {
        let prefs = Preferences.shared
        func parse(_ v: String) -> Int? {
            guard let n = Int(v.trimmingCharacters(in: .whitespaces)), values.contains(n) else { return nil }
            return n
        }
        return SettingsFileEntry(
            element: element, attribute: attribute, page: page,
            label: { rowLabel(labelKey) },
            current: { String(prefs[keyPath: path]) },
            problem: { parse($0) == nil ? t("Settings.ImportUnknownValue") : nil },
            isCurrent: { parse($0) == prefs[keyPath: path] },
            shown: { v in parse(v).map(name) ?? v },
            apply: { v in if let n = parse(v) { prefs[keyPath: path] = n } })
    }

    /// A picker over an enum, written as its raw value.
    static func choice<Value: RawRepresentable>(
        _ element: String, _ attribute: String, _ page: SettingsView.Page, _ labelKey: String,
        _ path: ReferenceWritableKeyPath<Preferences, Value>,
        _ options: @escaping @MainActor () -> [(Value, String)]
    ) -> SettingsFileEntry where Value.RawValue == String {
        let prefs = Preferences.shared
        func parse(_ v: String) -> Value? {
            guard options().contains(where: { $0.0.rawValue == v }) else { return nil }
            return Value(rawValue: v)
        }
        return SettingsFileEntry(
            element: element, attribute: attribute, page: page,
            label: { rowLabel(labelKey) },
            current: { prefs[keyPath: path].rawValue },
            problem: { parse($0) == nil ? t("Settings.ImportUnknownValue") : nil },
            isCurrent: { $0 == prefs[keyPath: path].rawValue },
            shown: { v in options().first { $0.0.rawValue == v }?.1 ?? v },
            apply: { v in if let value = parse(v) { prefs[keyPath: path] = value } })
    }

    /// A picker over strings kept as they are: the name of a theme, of a policy.
    static func text(_ element: String, _ attribute: String, _ page: SettingsView.Page, _ labelKey: String,
                     _ path: ReferenceWritableKeyPath<Preferences, String>,
                     _ options: @escaping @MainActor () -> [(String, String)]) -> SettingsFileEntry {
        let prefs = Preferences.shared
        return SettingsFileEntry(
            element: element, attribute: attribute, page: page,
            label: { rowLabel(labelKey) },
            current: { prefs[keyPath: path] },
            problem: { v in options().contains { $0.0 == v } ? nil : t("Settings.ImportUnknownValue") },
            isCurrent: { $0 == prefs[keyPath: path] },
            shown: { v in options().first { $0.0 == v }?.1 ?? v },
            apply: { v in if options().contains(where: { $0.0 == v }) { prefs[keyPath: path] = v } })
    }

    /// A folder on this Mac, or none. One that is not on this Mac is left as it is. `then`
    /// runs after a folder from a file has been applied.
    static func folder(_ element: String, _ attribute: String, _ page: SettingsView.Page, _ labelKey: String,
                       _ path: ReferenceWritableKeyPath<Preferences, String>,
                       then: (@MainActor () -> Void)? = nil) -> SettingsFileEntry {
        let prefs = Preferences.shared
        func there(_ p: String) -> Bool {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
        }
        return SettingsFileEntry(
            element: element, attribute: attribute, page: page,
            label: { rowLabel(labelKey) },
            current: { prefs[keyPath: path] },
            problem: { $0.isEmpty || there($0) ? nil : t("Settings.ImportFolderMissing") },
            isCurrent: { $0 == prefs[keyPath: path] },
            shown: { $0.isEmpty ? t("Settings.SharedFolderNone") : ($0 as NSString).abbreviatingWithTildeInPath },
            apply: { v in
                guard v.isEmpty || there(v) else { return }
                prefs[keyPath: path] = v
                then?()
            })
    }

    /// The interface language, which LanguageManager keeps rather than Preferences.
    static func language() -> SettingsFileEntry {
        let languages = LanguageManager.shared
        func options() -> [LanguageManager.Choice] { LanguageManager.Choice.allCases }
        return SettingsFileEntry(
            element: "General", attribute: "Language", page: .general,
            label: { rowLabel("Settings.LanguagePicker") },
            current: { languages.choice.rawValue },
            problem: { v in options().contains { $0.rawValue == v } ? nil : t("Settings.ImportUnknownValue") },
            isCurrent: { $0 == languages.choice.rawValue },
            shown: { v in options().first { $0.rawValue == v }?.displayName ?? v },
            apply: { v in
                if let c = options().first(where: { $0.rawValue == v }) { languages.choice = c }
            })
    }

    /// A row's label without the value some carry in it ("UI font size: %d").
    static func rowLabel(_ key: String) -> String {
        t(key).replacingOccurrences(of: #":?\s*%(?:d|@)\s*$"#, with: "", options: .regularExpression)
    }

    static func bool(_ v: String) -> Bool? {
        switch v.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    /// Sizes are whole points, so they are written without a fraction.
    static func number(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e9 ? String(Int(d)) : String(d)
    }
}

/// What the settings file holds: every setting in the Settings window, page by page in the
/// order of the window, the remembered RDP certificates and VNC servers with their pages, then
/// the external tools and the Quick Connect history. Master passwords are not in it (they are
/// in the Keychain, one per configuration file).
@MainActor
enum SettingsFileTable {
    // BEGIN settings-file coverage. Tests/MRNGCoreTests/SettingsFileTests.swift checks that
    // every @Published setting in Preferences.swift is named in this block, as a key path or
    // as one left out, and that the pages of Settings read nothing kept elsewhere that is not
    // in `stores`, so a setting added later cannot be forgotten here.
    static var entries: [SettingsFileEntry] { [
        .language(),
        .toggle("General", "RestoreWindows", .general, "Settings.RestoreWindows", \.restoreWindows),
        .toggle("General", "RestoreSessions", .general, "Settings.RestoreSessions", \.restoreSessions),
        .choice("General", "DoubleClickWithTab", .general, "Settings.DoubleClickWithTab", \.doubleClickWithTab) {
            DoubleClickWithTab.allCases.map { ($0, $0.label) }
        },
        .toggle("General", "ShowWhatsNewAfterUpdate", .general, "Settings.ShowWhatsNew", \.showWhatsNewAfterUpdate),
        // The ranges are the sliders' in SettingsView.
        .points("Appearance", "UIFontSize", .appearance, "Settings.UIFontSize", \.uiFontSize, 10...22),
        .points("Appearance", "RowHeight", .appearance, "Settings.RowHeight", \.rowHeight, 16...44),
        .toggle("Appearance", "ShowProtocol", .appearance, "Settings.ShowProtocol", \.showProtocol),
        .toggle("Appearance", "TabHoverPreview", .appearance, "Settings.TabHoverPreview", \.tabHoverPreview),
        .choice("Appearance", "FullScreenMenuBar", .appearance, "Settings.FullScreenMenuBar", \.fullScreenMenuBar) {
            [(.system, t("Settings.FullScreenMenuBar.System")),
             (.delayed, t("Settings.FullScreenMenuBar.Delayed")),
             (.immersive, t("Settings.FullScreenMenuBar.Immersive"))]
        },
        .choice("Keyboard", "LeftCommand", .keyboard, "Settings.LeftCommand", \.rdpLeftCommand) { commandRoles },
        .choice("Keyboard", "RightCommand", .keyboard, "Settings.RightCommand", \.rdpRightCommand) { commandRoles },
        .toggle("Keyboard", "LoneCommandStart", .keyboard, "Settings.LoneCommandStart", \.rdpLoneCommandStart),
        .toggle("Keyboard", "WinOnlyInFullScreen", .keyboard, "Settings.WinOnlyInFullScreen", \.rdpWinOnlyInFullScreen),
        .toggle("Keyboard", "CommandWClosesTab", .keyboard, "Settings.CommandWClosesTab", \.commandWClosesTab),
        .toggle("Keyboard", "CommandQQuits", .keyboard, "Settings.CommandQQuits", \.commandQQuits),
        // The values are the pickers' in SettingsView.
        .count("Saving", "AutosaveMinutes", .saving, "Settings.Autosave", \.autosaveMinutes, [0, 1, 2, 5, 10, 15, 30]) {
            $0 == 0 ? t("Settings.AutosaveOff") : String(format: t("Settings.AutosaveMinutes"), $0)
        },
        .count("Saving", "BackupKeepCount", .saving, "Settings.BackupKeep", \.backupKeepCount, [0, 5, 10, 20, 50, 100]) {
            $0 == 0 ? t("Settings.BackupKeepOff") : String(format: t("Settings.BackupKeepCount"), $0)
        },
        // After a reinstall it brings the folder back, and the configuration in it opens when
        // no window has a file open.
        .folder("Saving", "ConnectionsFolder", .saving, "Settings.ConFiles", \.connectionsFolderPath) {
            DispatchQueue.main.async { ConnectionsFolder.openIfNothingOpen() }
        },
        .toggle("Passwords", "ShowPasswordPlain", .passwords, "Settings.ShowPasswordPlain", \.showPasswordPlain),
        .points("Terminal", "FontSize", .terminal, "Settings.TerminalFontSize", \.terminalFontSize, 8...28),
        .text("Terminal", "Theme", .terminal, "Settings.TerminalTheme", \.terminalTheme) {
            TerminalThemes.names.map { ($0, TerminalThemes.title(of: $0)) }
        },
        .choice("Terminal", "CursorBlinkSpeed", .terminal, "Settings.CursorBlink", \.cursorBlinkSpeed) {
            CursorBlinkSpeed.allCases.map { ($0, $0.label) }
        },
        .count("Terminal", "ScrollbackLines", .terminal, "Settings.Scrollback", \.scrollbackLines,
               [1_000, 5_000, 10_000, 25_000, 50_000, 100_000]) {
            String(format: t("Settings.ScrollbackLines"), LanguageManager.shared.number($0))
        },
        .toggle("Terminal", "UpdateTabTitle", .terminal, "Settings.UpdateTabTitleFromTerminal", \.updateTabTitleFromTerminal),
        .toggle("Terminal", "OptionAsMeta", .terminal, "Settings.OptionAsMeta", \.optionAsMetaKey),
        .choice("TerminalDisconnect", "CloseTabOnExit", .terminalDisconnect, "Settings.TerminalCloseOnExit",
                \.terminalCloseOnExit) {
            TerminalCloseOnExit.allCases.map { ($0, $0.label) }
        },
        .toggle("TerminalDisconnect", "SSHKeepAlive", .terminalDisconnect, "Settings.SSHKeepAlive", \.sshKeepAlive),
        .toggle("RDPDisplay", "OptimizeForRetina", .rdpDisplay, "Settings.OptimizeForRetina", \.rdpOptimizeForRetina),
        .text("RDPDisplay", "Interpolation", .rdpDisplay, "Settings.Interpolation", \.rdpInterpolation) {
            [("automatic", t("Settings.Interpolation.Automatic")),
             ("smooth", t("Settings.Interpolation.Smooth")),
             ("sharp", t("Settings.Interpolation.Sharp"))]
        },
        .toggle("RDPKeyboard", "ScancodeTyping", .rdpKeyboard, "Settings.ScancodeTyping", \.rdpScancodeTyping),
        .toggle("RDPKeyboard", "OptionSendsAlt", .rdpKeyboard, "Settings.OptionSendsAlt", \.rdpOptionSendsAlt),
        .folder("RDPLocalResources", "SharedFolder", .rdpLocal, "Settings.SharedFolder", \.sharedFolderPath),
        .toggle("RDPDisconnect", "CloseTabOnDisconnect", .rdpDisconnect, "Settings.CloseTabOnDisconnect",
                \.closeTabOnDisconnect),
        .toggle("RDPDisconnect", "ReconnectWhenAvailable", .rdpDisconnect, "Settings.RDPReconnectWhenAvailable",
                \.rdpReconnectWhenAvailable),
        .toggle("RDPDisconnect", "ReconnectBringsTabToFront", .rdpDisconnect, "Settings.RDPReconnectBringsTabToFront",
                \.rdpReconnectBringsTabToFront),
        .text("RDPCertificates", "ServerVerification", .rdpCerts, "Settings.CertPolicy", \.rdpServerVerification) {
            [("ask", t("Settings.CertPolicy.Ask")),
             ("strict", t("Settings.CertPolicy.Strict")),
             ("acceptAll", t("Settings.CertPolicy.AcceptAll"))]
        },
        .toggle("RDPAdvanced", "NewerGraphics", .rdpAdvanced, "Settings.RDPNewerGraphics", \.rdpNewerGraphics),
        .toggle("RDPAdvanced", "DiagnosticLogging", .rdpAdvanced, "Settings.DiagnosticLogging", \.diagnosticLogging),
        .toggle("RDPAdvanced", "LogHideServers", .rdpAdvanced, "Settings.RDPLogHideServers", \.rdpLogHideServers),
        .toggle("RDPAdvanced", "LogHideFiles", .rdpAdvanced, "Settings.RDPLogHideFiles", \.rdpLogHideFiles),
        .toggle("VNCClipboard", "Clipboard", .vncClipboard, "Settings.VNCClipboard", \.vncClipboard),
        .toggle("VNCDisconnect", "CloseTabOnDisconnect", .vncDisconnect, "Settings.VNCCloseTabOnDisconnect",
                \.vncCloseTabOnDisconnect),
        .toggle("VNCAdvanced", "DiagnosticLogging", .vncAdvanced, "Settings.VNCDiagnosticLogging", \.vncDiagnosticLogging),
        .toggle("VNCAdvanced", "LogHideServers", .vncAdvanced, "Settings.VNCLogHideServers", \.vncLogHideServers),
    ] }

    /// The external tools, a Tool element each under ExternalTools.
    static let tools: ReferenceWritableKeyPath<Preferences, [ExternalTool]> = \.externalTools

    /// The remembered RDP certificates, a Certificate element each under RDPCertificates ›
    /// Remembered: the server, the fingerprint, and who the certificate was issued to, when it
    /// was trusted and until when it is valid.
    static var certificates: RDPCertificateTrust.DefaultsStore { .shared }

    /// The remembered RDP and VNC servers, a Server element each under RDPCertificates ›
    /// RememberedServers and VNCAdvanced › Remembered: the address, whether it has shown a
    /// certificate or was accepted without one, and when.
    static var rdpServers: KnownServers { .rdp }
    static var vncServers: KnownServers { .vnc }

    /// What the Command key pickers offer, as SettingsView names them.
    private static var commandRoles: [(CommandKeyRole, String)] {
        [(.mac, t("Settings.CommandKey.Mac")),
         (.ctrl, t("Settings.CommandKey.Ctrl")),
         (.win, t("Settings.CommandKey.Win"))]
    }

    /// Kept out of the file on purpose: they say what this Mac has done, not how it is set up.
    static let leftOut: Set<String> = [
        "lastWhatsNewBuild",                            // the release notes already shown here
        "settingsFolderEnabled", "settingsFolderPath",  // where this Mac saves the file
    ]

    /// What the pages of Settings show from elsewhere than Preferences, by the type that keeps
    /// it: where it is in the file, or why it is left out.
    static let stores: [String: String] = [
        "LanguageManager": "in the file: General, Language",
        "DefaultsStore": "in the file: the remembered RDP certificates (certificates above)",
        "KnownServers": "in the file: the remembered RDP and VNC servers (rdpServers, vncServers above)",
        "AppModel": "left out: the configuration in the front window, whose master password is in the Keychain",
        "WindowRegistry": "left out: which window is in front",
        "SettingsFileStore": "left out: whether the last save of this file worked",
        "OnePasswordService": "left out: whether this Mac has the 1Password CLI",
    ]
    // END settings-file coverage

    /// Not more than the field keeps itself (QuickConnectHistoryEntry.adding).
    static let historyLimit = 20

    /// The file's elements for the settings in use now.
    static func elements() -> [SettingsFile.Element] {
        let all = entries
        var out: [SettingsFile.Element] = []
        for page in SettingsView.Page.allCases {
            if page == .tools {
                out.append(SettingsFile.Element("ExternalTools", children: Preferences.shared[keyPath: tools].map {
                    SettingsFile.Element("Tool", [.init("Name", $0.name), .init("CommandLine", $0.commandLine)])
                }))
                continue
            }
            let mine = all.filter { $0.page == page }
            guard let name = mine.first?.element else { continue }
            let attributes: [SettingsFile.Attribute] = mine.map { .init($0.attribute, $0.current()) }
            // An empty list says there are none; a file without the list leaves them as they are.
            let remembered: [SettingsFile.Element] = switch page {
            case .rdpCerts:
                [SettingsFile.Element("Remembered", children: certificates.entries().map(certificateElement)),
                 SettingsFile.Element("RememberedServers", children: rdpServers.entries().map(serverElement))]
            case .vncAdvanced:
                [SettingsFile.Element("Remembered", children: vncServers.entries().map(serverElement))]
            default:
                []
            }
            out.append(SettingsFile.Element(name, attributes, children: remembered))
        }
        out.append(SettingsFile.Element("QuickConnect", [.init("Protocol", QuickConnectHistory.lastProtocol)],
                                        children: QuickConnectHistory.entries.map { e in
            var a: [SettingsFile.Attribute] = [.init("Protocol", e.protocolType), .init("Address", e.address)]
            // The 1Password item it logged on with: a reference to the item, not a secret.
            if let op = e.onePassword { a.append(.init("OnePassword", op)) }
            return SettingsFile.Element("Entry", a)
        }))
        return out
    }

    private static func certificateElement(_ c: RDPCertificateTrust.RememberedCertificate) -> SettingsFile.Element {
        var a: [SettingsFile.Attribute] = [.init("Server", c.key), .init("Fingerprint", c.fingerprint)]
        if let d = c.details {
            a.append(.init("Subject", d.subject))
            a.append(.init("Trusted", SettingsFile.timestamp(d.trusted)))
            if let notAfter = d.notAfter { a.append(.init("NotAfter", SettingsFile.timestamp(notAfter))) }
        }
        return SettingsFile.Element("Certificate", a)
    }

    /// A Certificate element of a file, nil unless it names a server ("host:port") and a
    /// fingerprint. Details count only complete, as the store keeps them.
    static func certificate(_ e: SettingsFile.Element) -> RDPCertificateTrust.RememberedCertificate? {
        guard let server = storeKey(e.value("Server")),
              let fingerprint = e.value("Fingerprint")?.trimmingCharacters(in: .whitespaces).uppercased(),
              fingerprint.range(of: #"^[0-9A-F]{2}(:[0-9A-F]{2})+$"#, options: .regularExpression) != nil
        else { return nil }
        let dates = ISO8601DateFormatter()
        var details: RDPCertificateTrust.RememberedCertificate.Details?
        if let subject = e.value("Subject"), let trusted = e.value("Trusted").flatMap(dates.date(from:)) {
            details = .init(subject: subject, notAfter: e.value("NotAfter").flatMap(dates.date(from:)), trusted: trusted)
        }
        return .init(key: server, fingerprint: fingerprint, details: details)
    }

    private static func serverElement(_ s: KnownServer) -> SettingsFile.Element {
        SettingsFile.Element("Server", [.init("Address", s.key), .init("Certificate", s.verified ? "true" : "false"),
                                        .init("Since", SettingsFile.timestamp(s.since))])
    }

    /// A Server element of a file, nil unless all three are in it: a server that is taken for
    /// an accepted one gets the password without asking.
    static func server(_ e: SettingsFile.Element) -> KnownServer? {
        guard let server = storeKey(e.value("Address")),
              let verified = e.value("Certificate").flatMap(SettingsFileEntry.bool),
              let since = e.value("Since").flatMap(ISO8601DateFormatter().date(from:)) else { return nil }
        return .init(key: server, verified: verified, since: since)
    }

    /// A server as the stores name it, "host:port"; nil for anything else.
    private static func storeKey(_ value: String?) -> String? {
        guard let key = value?.trimmingCharacters(in: .whitespaces).lowercased(),
              key.range(of: #"^[^\s:][^\s]*:\d{1,5}$"#, options: .regularExpression) != nil else { return nil }
        return key
    }
}

/// Writes the settings to confSettings.xml in the folder chosen in Settings › Saving, the way
/// a configuration is saved: at the autosave interval when something has changed since the
/// last write, and at quit; each write first copies the file into the backups folder beside it.
///
/// Two Macs writing to one file (a synced folder) each write their own settings when one of
/// them changes; the last write wins and the other's version stays in backups.
@MainActor
final class SettingsFileStore: ObservableObject {
    static let shared = SettingsFileStore()

    enum Problem: Equatable {
        /// The folder is not there: a disk that was ejected, a share not mounted.
        case folderMissing
        case failed(String)
    }

    /// Why the last write did not happen; nil after one that did.
    @Published private(set) var problem: Problem?
    /// Counts the writes, so the row in Settings shows the time of the latest.
    @Published private(set) var writes = 0

    private let prefs = Preferences.shared
    /// What was last written, or found in the file at the first look, without the version
    /// and time it was written at. Nil until then.
    private var lastBody: String?
    private var timer: Timer?
    private var timerMinutes = 0
    private var relay: AnyCancellable?
    private var mountObserver: NSObjectProtocol?

    private init() {}

    /// The file the settings are written to, nil while the switch is off.
    var url: URL? {
        guard prefs.settingsFolderEnabled, !prefs.settingsFolderPath.isEmpty else { return nil }
        return Self.file(in: URL(fileURLWithPath: prefs.settingsFolderPath, isDirectory: true))
    }

    /// The settings file of a folder: always confSettings.xml.
    static func file(in folder: URL) -> URL {
        folder.appendingPathComponent(SettingsFile.defaultFileName)
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let marketing = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(marketing) (\(build))"
    }

    /// The file as it would be written now.
    static func text(saved: Date = Date()) -> String {
        SettingsFile.xml(SettingsFileTable.elements(), app: appVersion, saved: saved)
    }

    static func folderExists(for url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &dir)
            && dir.boolValue
    }

    /// Called once at launch.
    func start() {
        guard relay == nil else { return }
        relay = prefs.objectWillChange.sink { [weak self] _ in
            // The interval may be what is changing, and objectWillChange comes before the
            // new value is in; rescheduling is a no-op if it isn't.
            DispatchQueue.main.async { self?.reschedule() }
        }
        // A disk or a share that comes back may be where the file goes.
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.retryIfWaiting() }
        }
        reschedule()
    }

    private func reschedule() {
        let minutes = prefs.autosaveMinutes
        guard minutes != timerMinutes else { return }
        timerMinutes = minutes
        timer?.invalidate()
        timer = nil
        guard minutes > 0 else { return }
        let t = Timer(timeInterval: TimeInterval(minutes) * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeIfChanged() }
        }
        // .common so it keeps firing while a menu is open or a window is being dragged.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Write the file if a setting has changed since the last write. A write that did not
    /// happen leaves the last one as it was, so the next call tries again.
    func writeIfChanged() {
        guard let url else { return }
        let elements = SettingsFileTable.elements()
        if lastBody == nil { lastBody = Self.bodyOnDisk(url) }
        guard SettingsFile.xml(elements, app: nil, saved: nil) != lastBody else {
            // What waited for the folder was changed back meanwhile: the file already holds it.
            if problem == .folderMissing, Self.folderExists(for: url) { problem = nil }
            return
        }
        write(elements, to: url)
    }

    /// After the folder was missing: try again now rather than at the next interval.
    func retryIfWaiting() {
        guard problem != nil else { return }
        writeIfChanged()
    }

    /// Start saving to `folder`, chosen with the switch in Settings or with Choose...: the
    /// settings in use are written at once, a file already there going to backups first.
    func enable(folder: URL) {
        prefs.settingsFolderPath = folder.path
        prefs.settingsFolderEnabled = true
        lastBody = nil
        problem = nil
        write(SettingsFileTable.elements(), to: Self.file(in: folder))
    }

    /// Keep saving to the folder whose settings were just imported. Nothing is written unless
    /// something differs from its file, a setting this version does not have, say.
    func adopt(folder: URL) {
        prefs.settingsFolderPath = folder.path
        prefs.settingsFolderEnabled = true
        lastBody = nil
        problem = nil
        writeIfChanged()
    }

    func disable() {
        prefs.settingsFolderEnabled = false
        problem = nil
    }

    /// File › Export Settings...: a copy wherever it is asked for, which does not change where
    /// the settings are written. A file it replaces goes to backups first, as on every write.
    func export(to url: URL) throws {
        let elements = SettingsFileTable.elements()
        FileBackups.backUp(url, keep: prefs.backupKeepCount)
        try SettingsFile.xml(elements, app: Self.appVersion, saved: Date())
            .write(to: url, atomically: true, encoding: .utf8)
        if url.standardizedFileURL == self.url?.standardizedFileURL {
            lastBody = SettingsFile.xml(elements, app: nil, saved: nil)
            problem = nil
            writes += 1
        }
    }

    /// The settings in use, put among the copies of a file about to be imported before its
    /// settings replace them: importing that copy undoes the import.
    func keepCurrent(besides url: URL) {
        FileBackups.store(Data(Self.text().utf8), asCopyOf: url, keep: prefs.backupKeepCount)
    }

    private func write(_ elements: [SettingsFile.Element], to url: URL) {
        guard Self.folderExists(for: url) else {
            problem = .folderMissing
            return
        }
        FileBackups.backUp(url, keep: prefs.backupKeepCount)
        do {
            try SettingsFile.xml(elements, app: Self.appVersion, saved: Date())
                .write(to: url, atomically: true, encoding: .utf8)
        } catch {
            problem = .failed(error.localizedDescription)
            return
        }
        lastBody = SettingsFile.xml(elements, app: nil, saved: nil)
        problem = nil
        writes += 1
    }

    /// A file's text without the version and the time it was written at, which change on
    /// every write without any setting having changed.
    private static func bodyOnDisk(_ url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let start = text.range(of: "<" + SettingsFile.rootName),
              let end = text.range(of: ">", range: start.upperBound..<text.endIndex) else { return nil }
        let tag = String(text[start.lowerBound..<end.upperBound])
            .replacingOccurrences(of: #"\s(?:App|Saved)="[^"]*""#, with: "", options: .regularExpression)
        return text.replacingCharacters(in: start.lowerBound..<end.upperBound, with: tag)
    }
}

/// What importing a settings file would change, page by page, and what it cannot apply here.
@MainActor
struct SettingsImportPlan {
    struct Row: Identifiable {
        let id = UUID()
        let label: String
        let now: String
        let file: String
        /// Why it is not applied; nil for a change that is.
        var why: String?
    }

    struct Group: Identifiable {
        let id = UUID()
        let title: String
        let rows: [Row]
    }

    private(set) var groups: [Group] = []
    private(set) var skipped: [Row] = []
    private var settings: [(SettingsFileEntry, String)] = []
    private var tools: [ExternalTool]?
    private var certificates: [RDPCertificateTrust.RememberedCertificate]?
    private var rdpServers: [KnownServer]?
    private var vncServers: [KnownServer]?
    private var history: [QuickConnectHistoryEntry]?
    private var historyProtocol: String?

    var isEmpty: Bool { groups.isEmpty && skipped.isEmpty }

    /// Settings missing from the file are left as they are; so is anything this version or
    /// this Mac does not have, which is listed instead, with the reason.
    init(_ doc: SettingsFile.Document) {
        let entries = SettingsFileTable.entries
        let prefs = Preferences.shared
        let unknown = t("Settings.ImportUnknownSetting")
        var changes: [SettingsView.Page: [Row]] = [:]
        var historyRows: [Row] = []

        for element in doc.elements {
            switch element.name {
            case "ExternalTools":
                let list = element.children.filter { $0.name == "Tool" }.map {
                    ExternalTool(name: $0.value("Name") ?? "", commandLine: $0.value("CommandLine") ?? "")
                }
                let now = prefs[keyPath: SettingsFileTable.tools]
                guard list.map(\.name) != now.map(\.name) || list.map(\.commandLine) != now.map(\.commandLine)
                else { continue }
                changes[.tools, default: []].append(Row(label: t("Settings.Tools"),
                                                        now: Self.count(now.count, "Settings.ImportTools"),
                                                        file: Self.count(list.count, "Settings.ImportTools")))
                tools = list
            case "QuickConnect":
                let protocols = QuickConnectAddress.protocols
                let list = element.children.filter { $0.name == "Entry" }.compactMap { e -> QuickConnectHistoryEntry? in
                    guard let p = e.value("Protocol"), protocols.contains(p),
                          let address = e.value("Address"), !address.isEmpty else { return nil }
                    let op = e.value("OnePassword").flatMap { $0.isEmpty ? nil : $0 }
                    return QuickConnectHistoryEntry(address: address, protocolType: p, onePassword: op)
                }.prefix(SettingsFileTable.historyLimit)
                if let p = element.value("Protocol"), protocols.contains(p) { historyProtocol = p }
                let now = QuickConnectHistory.entries
                guard Array(list) != now else { continue }
                historyRows.append(Row(label: t("Settings.ImportHistory"),
                                       now: Self.count(now.count, "Settings.ImportEntries"),
                                       file: Self.count(list.count, "Settings.ImportEntries")))
                history = Array(list)
            default:
                let mine = entries.filter { $0.element == element.name }
                // A page this version does not have is named as the file names it.
                let title = mine.first?.page.title ?? element.name
                for a in element.attributes {
                    guard let entry = mine.first(where: { $0.attribute == a.name }) else {
                        skipped.append(Row(label: "\(title) › \(a.name)", now: "", file: a.value, why: unknown))
                        continue
                    }
                    if let why = entry.problem(a.value) {
                        skipped.append(Row(label: "\(title) › \(entry.label())", now: entry.shown(entry.current()),
                                           file: entry.shown(a.value), why: why))
                    } else if !entry.isCurrent(a.value) {
                        changes[entry.page, default: []].append(
                            Row(label: entry.label(), now: entry.shown(entry.current()), file: entry.shown(a.value)))
                        settings.append((entry, a.value))
                    }
                }
                // One of the element's lists, as far as it can be read; nil when the file has none.
                func remembered<Entry>(_ list: String, _ item: String,
                                       _ read: (SettingsFile.Element) -> Entry?) -> [Entry]? {
                    element.children.first { $0.name == list }?
                        .children.filter { $0.name == item }.compactMap(read)
                }
                // Whether the file's list goes in place of the one kept here: it does when it
                // names other servers, or keeps something else about one of them. A server named
                // twice keeps the last of the two, as replaceAll does.
                func replaces<Entry, Kept: Equatable>(_ now: [Entry], with list: [Entry], on page: SettingsView.Page,
                                                      _ label: String, _ kept: (Entry) -> (String, Kept)) -> Bool {
                    func byServer(_ l: [Entry]) -> [String: Kept] {
                        Dictionary(l.map(kept), uniquingKeysWith: { _, last in last })
                    }
                    guard byServer(list) != byServer(now) else { return false }
                    let number = LanguageManager.shared.number
                    changes[page, default: []].append(Row(label: SettingsFileEntry.rowLabel(label),
                                                          now: number(now.count), file: number(list.count)))
                    return true
                }
                switch element.name {
                case "RDPCertificates":
                    if let list = remembered("Remembered", "Certificate", SettingsFileTable.certificate),
                       replaces(SettingsFileTable.certificates.entries(), with: list, on: .rdpCerts,
                                "Settings.CertRemembered", { ($0.key, $0.fingerprint) }) { certificates = list }
                    if let list = remembered("RememberedServers", "Server", SettingsFileTable.server),
                       replaces(SettingsFileTable.rdpServers.entries(), with: list, on: .rdpCerts,
                                "Settings.VNCServersRemembered", { ($0.key, $0.verified) }) { rdpServers = list }
                case "VNCAdvanced":
                    if let list = remembered("Remembered", "Server", SettingsFileTable.server),
                       replaces(SettingsFileTable.vncServers.entries(), with: list, on: .vncAdvanced,
                                "Settings.VNCServersRemembered", { ($0.key, $0.verified) }) { vncServers = list }
                default:
                    break
                }
            }
        }
        groups = SettingsView.Page.allCases.compactMap { page in
            changes[page].map { Group(title: page.title, rows: $0) }
        }
        if !historyRows.isEmpty { groups.append(Group(title: "Quick Connect", rows: historyRows)) }
    }

    /// "3 tools", "1 tool": `key` holds the plural, `key` + "One" the singular.
    private static func count(_ n: Int, _ key: String) -> String {
        n == 1 ? t(key + "One") : String(format: t(key), n)
    }

    func apply() {
        for (entry, value) in settings { entry.apply(value) }
        if let tools { Preferences.shared[keyPath: SettingsFileTable.tools] = tools }
        if let certificates { SettingsFileTable.certificates.replaceAll(with: certificates) }
        if let rdpServers { SettingsFileTable.rdpServers.replaceAll(with: rdpServers) }
        if let vncServers { SettingsFileTable.vncServers.replaceAll(with: vncServers) }
        if let history { QuickConnectHistory.replace(with: history) }
        if let historyProtocol { QuickConnectHistory.lastProtocol = historyProtocol }
    }
}
