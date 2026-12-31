// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRNGCore

/// Settings, laid out like the connection editor: the app and the pages on the left, one
/// page of grouped rows on the right.
///
/// The pages follow the editor's too. What applies to every connection comes first, then
/// a group for each protocol, so a setting for RDP is found under RDP in both windows.
/// Every change applies at once, which leaves out the editor's Discard / Apply bar.
struct SettingsView: View {
    // Observed so every t(...) re-evaluates on a language change.
    @EnvironmentObject var lang: LanguageManager
    @ObservedObject private var prefs = Preferences.shared
    /// The master password belongs to one file, so its row follows the frontmost window.
    @ObservedObject private var registry = WindowRegistry.shared
    @State private var page: Page = .general
    @State private var changingMaster = false
    /// As far as the screen it opens on allows.
    @State private var least = Self.least(in: NSScreen.main?.visibleFrame.size ?? Self.wholeWindow)

    enum Page: String, CaseIterable, Identifiable {
        case general, appearance, keyboard, saving, passwords
        case terminal, terminalDisconnect
        case rdpDisplay, rdpKeyboard, rdpLocal, rdpDisconnect, rdpCerts, rdpAdvanced
        case vncClipboard, vncDisconnect, vncAdvanced
        case tools
        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .general: return "gearshape.fill"
            case .appearance: return "paintbrush.fill"
            case .keyboard, .rdpKeyboard: return "keyboard.fill"
            case .saving: return "doc.fill"
            case .passwords: return "key.fill"
            case .terminal: return "terminal.fill"
            case .rdpDisplay: return "display"
            case .rdpLocal: return "speaker.wave.2.fill"
            case .terminalDisconnect, .rdpDisconnect, .vncDisconnect: return "arrow.triangle.2.circlepath"
            case .rdpCerts: return "checkmark.shield.fill"
            case .vncClipboard: return "clipboard.fill"
            case .tools: return "wrench.and.screwdriver.fill"
            case .rdpAdvanced, .vncAdvanced: return "slider.horizontal.3"
            }
        }

        /// The square behind the symbol. The pages the editor has as well keep its colours.
        var tint: Color {
            switch self {
            case .general, .tools: return Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255)
            case .appearance, .rdpCerts: return Color(red: 0x00 / 255, green: 0x7A / 255, blue: 0xFF / 255)
            case .keyboard, .rdpKeyboard, .rdpAdvanced, .vncAdvanced: return Color(red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255)
            case .saving: return Color(red: 0x30 / 255, green: 0xB0 / 255, blue: 0xC7 / 255)
            case .passwords: return Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255)
            case .terminal: return Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255)
            case .rdpDisplay: return Color(red: 0x5E / 255, green: 0x5C / 255, blue: 0xE6 / 255)
            case .rdpLocal: return Color(red: 0xFF / 255, green: 0x37 / 255, blue: 0x5F / 255)
            case .terminalDisconnect, .rdpDisconnect, .vncDisconnect:
                return Color(red: 0x34 / 255, green: 0xC7 / 255, blue: 0x59 / 255)
            case .vncClipboard: return Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255)
            }
        }

        /// The name in the sidebar, where the heading above says the protocol.
        var label: String {
            switch self {
            case .general: return t("Editor.Category.General")
            case .appearance: return t("Settings.Appearance")
            case .keyboard, .rdpKeyboard: return t("Settings.Page.Keyboard")
            case .saving: return t("Settings.Page.Saving")
            case .passwords: return t("Settings.Page.Passwords")
            case .terminal: return t("Settings.Page.Terminal")
            case .rdpDisplay: return t("Editor.Display")
            case .rdpLocal: return t("Editor.Page.LocalResources")
            case .terminalDisconnect, .rdpDisconnect, .vncDisconnect: return t("Settings.Page.Disconnect")
            case .rdpCerts: return t("Settings.Page.Certificates")
            case .vncClipboard: return t("Settings.Page.Clipboard")
            case .tools: return t("Settings.Tools")
            case .rdpAdvanced, .vncAdvanced: return t("Editor.Category.Advanced")
            }
        }

        /// The title over the page, which names the protocol the sidebar heading gave.
        var title: String {
            switch self {
            case .rdpDisplay: return t("Editor.Page.RDPDisplay")
            case .rdpKeyboard: return t("Settings.Page.RDPKeyboard")
            case .rdpLocal: return t("Editor.Page.RDPLocalResources")
            case .terminalDisconnect: return t("Settings.Page.TerminalDisconnect")
            case .rdpDisconnect: return t("Settings.Page.RDPDisconnect")
            case .rdpCerts: return t("Settings.Page.RDPCertificates")
            case .rdpAdvanced: return t("Settings.Page.RDPAdvanced")
            case .vncClipboard: return t("Settings.Page.VNCClipboard")
            case .vncDisconnect: return t("Settings.Page.VNCDisconnect")
            case .vncAdvanced: return t("Settings.Page.VNCAdvanced")
            default: return label
            }
        }
    }

    /// A line of the sidebar.
    private enum SidebarLine {
        case page(Page)
        case heading(String)
        case gap
    }

    private static let lines: [SidebarLine] = [
        .page(.general), .page(.appearance), .page(.keyboard), .page(.saving), .page(.passwords),
        .heading("SSH · Telnet"), .page(.terminal), .page(.terminalDisconnect),
        .heading("RDP"), .page(.rdpDisplay), .page(.rdpKeyboard), .page(.rdpLocal), .page(.rdpDisconnect), .page(.rdpCerts),
        .page(.rdpAdvanced),
        .heading("VNC"), .page(.vncClipboard), .page(.vncDisconnect), .page(.vncAdvanced),
        .gap, .page(.tools),
    ]

    /// With its title bar: the size it opens at, and its least.
    private static let wholeWindow = CGSize(width: 1100, height: 720)

    /// What is left for the content. A screen may have less room than the window wants.
    static func least(in room: CGSize) -> CGSize {
        let titleBar = NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height
        return CGSize(width: min(wholeWindow.width, room.width), height: min(wholeWindow.height, room.height) - titleBar)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 216)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // It opens at its smallest: .windowResizability(.contentMinSize) on the scene keeps
        // the min. No max, so the window can be dragged freely larger.
        .frame(minWidth: least.width, idealWidth: least.width, minHeight: least.height, idealHeight: least.height)
        // The scene's own title stays in the language the window was opened in.
        .navigationTitle(t("Settings.Title"))
        // Made anew for another language; the page shown stays, since it is this view's state.
        .id(lang.choice)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                appCard
                ForEach(Array(Self.lines.enumerated()), id: \.offset) { _, line in
                    switch line {
                    case .page(let p):
                        SidebarPageButton(symbol: p.symbol, tint: p.tint, label: p.label,
                                          selected: p == page) { page = p }
                    case .heading(let text):
                        SidebarHeading(text: text)
                    case .gap:
                        Color.clear.frame(height: 10)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
        }
        .background(Color.primary.opacity(0.04))
    }

    /// The app at the top of the sidebar, where the editor shows the connection: the
    /// version these settings belong to.
    private var appCard: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "mRemoteNXT").fontWeight(.semibold).lineLimit(1)
                Text(verbatim: Self.version)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let marketing = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(marketing) (\(build))"
    }

    // MARK: - Pages

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.title)
                .font(.system(size: 15, weight: .bold))
                .padding(.horizontal, 22)
                .padding(.top, 16)
            Form {
                switch page {
                case .general: generalPage
                case .appearance: appearancePage
                case .keyboard: keyboardPage
                case .saving: savingPage
                case .passwords: passwordsPage
                case .terminal: terminalPage
                case .terminalDisconnect: terminalDisconnectPage
                case .rdpDisplay: rdpDisplayPage
                case .rdpKeyboard: rdpKeyboardPage
                case .rdpLocal: rdpLocalPage
                case .rdpDisconnect: rdpDisconnectPage
                case .rdpCerts: rdpCertsPage
                case .rdpAdvanced: rdpAdvancedPage
                case .vncClipboard: vncClipboardPage
                case .vncDisconnect: vncDisconnectPage
                case .vncAdvanced: vncAdvancedPage
                case .tools: toolsPage
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .toggleStyle(.switch)
            .id(page)
        }
    }

    @ViewBuilder private var generalPage: some View {
        Section {
            noted(t("Settings.LanguageMenusNote")) {
                Picker(t("Settings.LanguagePicker"), selection: $lang.choice) {
                    ForEach(LanguageManager.Choice.allCases) { c in
                        Text(c.displayName).tag(c)
                    }
                }
                .pickerStyle(.menu)
            }
        }
        Section {
            noted(t("Settings.RestoreWindowsNote")) {
                Toggle(t("Settings.RestoreWindows"), isOn: $prefs.restoreWindows)
            }
            Toggle(t("Settings.RestoreSessions"), isOn: $prefs.restoreSessions)
            noted(t("Settings.DoubleClickWithTabNote")) {
                widePicker(t("Settings.DoubleClickWithTab"), selection: $prefs.doubleClickWithTab) {
                    ForEach(DoubleClickWithTab.allCases) { Text($0.label).tag($0) }
                }
            }
            noted(t("Settings.ShowWhatsNewNote")) {
                Toggle(t("Settings.ShowWhatsNew"), isOn: $prefs.showWhatsNewAfterUpdate)
            }
        }
    }

    @ViewBuilder private var appearancePage: some View {
        Section {
            slider(t("Settings.UIFontSize"), $prefs.uiFontSize, 10...22)
            slider(t("Settings.RowHeight"), $prefs.rowHeight, 16...44)
            Toggle(t("Settings.ShowProtocol"), isOn: $prefs.showProtocol)
        }
        Section {
            noted(t("Settings.TabHoverPreviewNote")) {
                Toggle(t("Settings.TabHoverPreview"), isOn: $prefs.tabHoverPreview)
            }
            noted(t("Settings.FullScreenMenuBarNote")) {
                Picker(t("Settings.FullScreenMenuBar"), selection: $prefs.fullScreenMenuBar) {
                    Text(t("Settings.FullScreenMenuBar.System")).tag(FullScreenMenuBarMode.system)
                    Text(t("Settings.FullScreenMenuBar.Delayed")).tag(FullScreenMenuBarMode.delayed)
                    Text(t("Settings.FullScreenMenuBar.Immersive")).tag(FullScreenMenuBarMode.immersive)
                }
            }
        }
    }

    /// The keys that act the same in every kind of session.
    @ViewBuilder private var keyboardPage: some View {
        Section {
            noted(t("Settings.CommandKeysNote")) {
                commandRolePicker(t("Settings.LeftCommand"), selection: $prefs.rdpLeftCommand)
                commandRolePicker(t("Settings.RightCommand"), selection: $prefs.rdpRightCommand)
            }
            // Shown only where they do something, so no switch sits disabled showing a
            // stored state that doesn't apply.
            if prefs.rdpLeftCommand == .win {
                noted(t("Settings.LoneCommandStartNote")) {
                    Toggle(t("Settings.LoneCommandStart"), isOn: $prefs.rdpLoneCommandStart)
                }
            }
            if prefs.rdpLeftCommand == .win || prefs.rdpRightCommand == .win {
                noted(t("Settings.WinOnlyInFullScreenNote")) {
                    Toggle(t("Settings.WinOnlyInFullScreen"), isOn: $prefs.rdpWinOnlyInFullScreen)
                }
            }
            noted(t("Settings.CommandWClosesTabNote")) {
                Toggle(t("Settings.CommandWClosesTab"), isOn: $prefs.commandWClosesTab)
            }
            if prefs.rdpLeftCommand == .ctrl || prefs.rdpRightCommand == .ctrl {
                noted(t("Settings.CommandQQuitsNote")) {
                    Toggle(t("Settings.CommandQQuits"), isOn: $prefs.commandQQuits)
                }
            }
        }
    }

    @ViewBuilder private var savingPage: some View {
        Section {
            noted(t("Settings.AutosaveNote")) {
                Picker(t("Settings.Autosave"), selection: $prefs.autosaveMinutes) {
                    Text(t("Settings.AutosaveOff")).tag(0)
                    ForEach([1, 2, 5, 10, 15, 30], id: \.self) { m in
                        Text(String(format: t("Settings.AutosaveMinutes"), m)).tag(m)
                    }
                }
            }
            noted(t("Settings.BackupKeepNote")) {
                Picker(t("Settings.BackupKeep"), selection: $prefs.backupKeepCount) {
                    Text(t("Settings.BackupKeepOff")).tag(0)
                    ForEach([5, 10, 20, 50, 100], id: \.self) { n in
                        Text(String(format: t("Settings.BackupKeepCount"), n)).tag(n)
                    }
                }
            }
        }
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(t("Settings.SettingsFolderSave"), isOn: settingsFolderSwitch)
                note(t("Settings.SettingsFolderNote"))
            }
            if prefs.settingsFolderEnabled {
                SettingsFolderRow()
            }
        } header: {
            Text(t("Settings.SettingsFile"))
        } footer: {
            note(t("Settings.SettingsFileMenuNote"))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        Section {
            ConnectionsFolderRow()
        } header: {
            Text(t("Settings.ConFiles"))
        }
    }

    /// On asks for the folder, and the settings are saved there at once (or, when it already
    /// holds some, once the sheet that asks about them is answered); cancelling leaves the
    /// switch off.
    private var settingsFolderSwitch: Binding<Bool> {
        Binding(
            get: { prefs.settingsFolderEnabled },
            set: { on in
                if on {
                    // After the click has been handled: the panel is modal. Cancelled, the
                    // switch the click turned on is drawn off again.
                    DispatchQueue.main.async {
                        if !SettingsFileUI.chooseFolder() { prefs.objectWillChange.send() }
                    }
                } else {
                    SettingsFileStore.shared.disable()
                }
            })
    }

    @ViewBuilder private var passwordsPage: some View {
        Section {
            masterPasswordRow
            Toggle(t("Settings.ShowPasswordPlain"), isOn: $prefs.showPasswordPlain)
        }
        OnePasswordSettings()
    }

    /// SSH and Telnet tabs: the terminal they draw in.
    @ViewBuilder private var terminalPage: some View {
        Section {
            slider(t("Settings.TerminalFontSize"), $prefs.terminalFontSize, 8...28)
            Picker(t("Settings.TerminalTheme"), selection: $prefs.terminalTheme) {
                ForEach(TerminalThemes.names, id: \.self) { Text(TerminalThemes.title(of: $0)).tag($0) }
            }
            Picker(t("Settings.CursorBlink"), selection: $prefs.cursorBlinkSpeed) {
                ForEach(CursorBlinkSpeed.allCases) { s in
                    Text(s.label).tag(s)
                }
            }
            noted(t("Settings.ScrollbackNote")) {
                Picker(t("Settings.Scrollback"), selection: $prefs.scrollbackLines) {
                    ForEach([1_000, 5_000, 10_000, 25_000, 50_000, 100_000], id: \.self) { n in
                        Text(String(format: t("Settings.ScrollbackLines"),
                                    LanguageManager.shared.number(n))).tag(n)
                    }
                }
            }
            Toggle(t("Settings.UpdateTabTitleFromTerminal"), isOn: $prefs.updateTabTitleFromTerminal)
        }
        Section {
            noted(t("Settings.OptionAsMetaNote")) {
                Toggle(t("Settings.OptionAsMeta"), isOn: $prefs.optionAsMetaKey)
            }
        }
    }

    @ViewBuilder private var rdpDisplayPage: some View {
        Section {
            noted(t("Settings.OptimizeForRetinaNote")) {
                Toggle(t("Settings.OptimizeForRetina"), isOn: $prefs.rdpOptimizeForRetina)
            }
            noted(t("Settings.InterpolationNote")) {
                Picker(t("Settings.Interpolation"), selection: $prefs.rdpInterpolation) {
                    Text(t("Settings.Interpolation.Automatic")).tag("automatic")
                    Text(t("Settings.Interpolation.Smooth")).tag("smooth")
                    Text(t("Settings.Interpolation.Sharp")).tag("sharp")
                }
            }
        }
    }

    @ViewBuilder private var rdpKeyboardPage: some View {
        Section {
            noted(t("Settings.ScancodeTypingNote")) {
                Toggle(t("Settings.ScancodeTyping"), isOn: $prefs.rdpScancodeTyping)
            }
            noted(t("Settings.OptionSendsAltNote")) {
                Toggle(t("Settings.OptionSendsAlt"), isOn: $prefs.rdpOptionSendsAlt)
            }
        }
    }

    @ViewBuilder private var rdpLocalPage: some View {
        Section {
            noted(t("Settings.SharedFolderNote")) {
                HStack {
                    Text(t("Settings.SharedFolder"))
                    Spacer()
                    Text(prefs.sharedFolderPath.isEmpty
                         ? t("Settings.SharedFolderNone")
                         : (prefs.sharedFolderPath as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                    Button(t("Settings.SharedFolderChoose")) {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.prompt = t("Settings.SharedFolderChoose")
                        if panel.runModal() == .OK, let url = panel.url {
                            prefs.sharedFolderPath = url.path
                        }
                    }
                    if !prefs.sharedFolderPath.isEmpty {
                        Button(t("Settings.SharedFolderClear")) { prefs.sharedFolderPath = "" }
                    }
                }
            }
        }
    }

    /// SSH, Telnet and SFTP tabs once their session has ended: PuTTY's "Close window on exit".
    @ViewBuilder private var terminalDisconnectPage: some View {
        Section {
            noted(t("Settings.TerminalCloseOnExitNote")) {
                Picker(t("Settings.TerminalCloseOnExit"), selection: $prefs.terminalCloseOnExit) {
                    ForEach(TerminalCloseOnExit.allCases) { Text($0.label).tag($0) }
                }
            }
            noted(t("Settings.SSHKeepAliveNote")) {
                Toggle(t("Settings.SSHKeepAlive"), isOn: $prefs.sshKeepAlive)
            }
        }
    }

    @ViewBuilder private var rdpDisconnectPage: some View {
        Section {
            Toggle(t("Settings.CloseTabOnDisconnect"), isOn: $prefs.closeTabOnDisconnect)
            noted(t("Settings.RDPReconnectWhenAvailableNote")) {
                Toggle(t("Settings.RDPReconnectWhenAvailable"), isOn: $prefs.rdpReconnectWhenAvailable)
            }
            Toggle(t("Settings.RDPReconnectBringsTabToFront"), isOn: $prefs.rdpReconnectBringsTabToFront)
        }
    }

    @ViewBuilder private var rdpCertsPage: some View {
        Section {
            // The note turns red under Accept all, which is why it is not noted().
            VStack(alignment: .leading, spacing: 4) {
                Picker(t("Settings.CertPolicy"), selection: $prefs.rdpServerVerification) {
                    Text(t("Settings.CertPolicy.Ask")).tag("ask")
                    Text(t("Settings.CertPolicy.Strict")).tag("strict")
                    Text(t("Settings.CertPolicy.AcceptAll")).tag("acceptAll")
                }
                Text(t(prefs.rdpServerVerification == "acceptAll" ? "Settings.CertPolicyInsecureNote" : "Settings.CertPolicyNote"))
                    .font(.caption)
                    .foregroundStyle(prefs.rdpServerVerification == "acceptAll" ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            RememberedCertificatesRow()
        }
        Section {
            noted(t("Settings.RDPServersNote")) {
                RememberedServersRow(servers: KnownServers.rdp, title: t("Settings.RDPServersTitle"),
                                     accepted: "Settings.RDPServerAccepted")
            }
        }
    }

    @ViewBuilder private var rdpAdvancedPage: some View {
        Section {
            noted(t("Settings.RDPNewerGraphicsNote")) {
                Toggle(t("Settings.RDPNewerGraphics"), isOn: $prefs.rdpNewerGraphics)
            }
        }
        Section {
            loggingRow(t("Settings.DiagnosticLogging"), isOn: $prefs.diagnosticLogging,
                       note: t("Settings.DiagnosticLoggingNote"))
            // They keep their values while there is no log, so the next one hides the same.
            Group {
                noted(t("Settings.RDPLogHideServersNote")) {
                    Toggle(t("Settings.RDPLogHideServers"), isOn: $prefs.rdpLogHideServers)
                }
                noted(t("Settings.RDPLogHideFilesNote")) {
                    Toggle(t("Settings.RDPLogHideFiles"), isOn: $prefs.rdpLogHideFiles)
                }
            }
            .disabled(!prefs.diagnosticLogging)
        }
    }

    @ViewBuilder private var vncClipboardPage: some View {
        Section {
            noted(t("Settings.VNCClipboardNote")) {
                Toggle(t("Settings.VNCClipboard"), isOn: $prefs.vncClipboard)
            }
        }
    }

    @ViewBuilder private var vncDisconnectPage: some View {
        Section {
            Toggle(t("Settings.VNCCloseTabOnDisconnect"), isOn: $prefs.vncCloseTabOnDisconnect)
        }
    }

    @ViewBuilder private var vncAdvancedPage: some View {
        Section {
            noted(t("Settings.VNCServersNote")) {
                RememberedServersRow(servers: KnownServers.vnc, title: t("Settings.VNCServersTitle"),
                                     accepted: "Settings.VNCServerAccepted")
            }
        }
        Section {
            loggingRow(t("Settings.VNCDiagnosticLogging"), isOn: $prefs.vncDiagnosticLogging,
                       note: t("Settings.VNCDiagnosticLoggingNote"))
            // As at RDP, it keeps its value while there is no log.
            noted(t("Settings.VNCLogHideServersNote")) {
                Toggle(t("Settings.VNCLogHideServers"), isOn: $prefs.vncLogHideServers)
            }
            .disabled(!prefs.vncDiagnosticLogging)
        }
    }

    /// The external tools: a name and a command line each, the macros said above them.
    @ViewBuilder private var toolsPage: some View {
        Section {
            ForEach(prefs.externalTools) { tool in
                let edited = binding(to: tool)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField(t("Settings.ToolNamePlaceholder"), text: edited.name,
                                  prompt: Text(t("Settings.ToolNamePlaceholder")))
                        Button(role: .destructive) {
                            prefs.externalTools.removeAll { $0.id == tool.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    TextField(t("Settings.ToolCommandPlaceholder"), text: onOneLine(edited.commandLine),
                              prompt: Text(t("Settings.ToolCommandPlaceholder")))
                        .font(.system(.callout, design: .monospaced))
                }
                // A grouped form puts a field's title on the left and its text on the
                // right; these are plain fields, the title only for VoiceOver.
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .padding(.vertical, 2)
            }
        } header: {
            Text(t("Settings.ToolsMacros"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button {
                prefs.externalTools.append(ExternalTool(name: "New tool", commandLine: ""))
            } label: {
                Label(t("Settings.ToolAdd"), systemImage: "plus")
            }
        }
    }

    /// The tool with this id, wherever it stands. A binding out of `ForEach($…)` goes by the place in
    /// the list, and the field that has the keyboard reads its text once more after its tool is deleted:
    /// with the last tool that place is gone, and the app with it.
    private func binding(to tool: ExternalTool) -> Binding<ExternalTool> {
        Binding {
            prefs.externalTools.first { $0.id == tool.id } ?? tool
        } set: { changed in
            guard let at = prefs.externalTools.firstIndex(where: { $0.id == tool.id }) else { return }
            prefs.externalTools[at] = changed
        }
    }

    /// A log that got into a command by mistake, before `TextEditing` refused it, shown on one line:
    /// what a field is slow at is the number of lines, and with thousands of them this page did not
    /// open. A field writes its text back as soon as it has the keyboard; the command stays as it is
    /// until somebody changes it.
    private func onOneLine(_ command: Binding<String>) -> Binding<String> {
        func shown() -> String {
            let whole = command.wrappedValue
            guard whole.utf16.count > TextEditing.longest else { return whole }
            return whole.components(separatedBy: .newlines).joined(separator: " ")
        }
        return Binding(get: shown) { if $0 != shown() { command.wrappedValue = $0 } }
    }

    // MARK: - Rows

    /// The master password is a property of one configuration file, so it names the file it
    /// will change — with several windows open, "the master password" is ambiguous.
    @ViewBuilder private var masterPasswordRow: some View {
        let model = registry.frontModel
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(t("Settings.MasterPassword"))
                Spacer()
                Text(model?.hasCustomMasterPassword == true
                     ? t("Settings.MasterPasswordCustom")
                     : t("Settings.MasterPasswordDefault"))
                    .foregroundStyle(model?.hasCustomMasterPassword == true ? Color.secondary : Color.red)
                Button(t("Settings.MasterPasswordChange")) { changingMaster = true }
                    .disabled(model?.doc == nil)
            }
            if let name = model?.fileURL?.lastPathComponent {
                note(String(format: t("Settings.MasterPasswordFor"), name))
            }
            note(t("Settings.MasterPasswordNote"))
        }
        .sheet(isPresented: $changingMaster) {
            if let model {
                ChangeMasterPasswordSheet(isPresented: $changingMaster).environmentObject(model)
            } else {
                VStack(spacing: 14) {
                    Text(t("Placeholder.NoFile"))
                    Button(t("Delete.Cancel")) { changingMaster = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(30)
            }
        }
    }

    /// A size in points, which the label says as the slider moves.
    private func slider(_ format: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            Text(String(format: format, Int(value.wrappedValue)))
            Slider(value: value, in: range, step: 1)
        }
    }

    private func commandRolePicker(_ title: String, selection: Binding<CommandKeyRole>) -> some View {
        Picker(title, selection: selection) {
            Text(t("Settings.CommandKey.Mac")).tag(CommandKeyRole.mac)
            Text(t("Settings.CommandKey.Ctrl")).tag(CommandKeyRole.ctrl)
            Text(t("Settings.CommandKey.Win")).tag(CommandKeyRole.win)
        }
    }

    /// The switch of a diagnostic log. While it is on, the row also says where the log is and
    /// opens its folder.
    private func loggingRow(_ label: String, isOn: Binding<Bool>, note text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(label, isOn: isOn)
            if isOn.wrappedValue {
                HStack {
                    note(text)
                    Spacer()
                    Button(t("Settings.RevealLog")) {
                        NSWorkspace.shared.selectFile(
                            nil, inFileViewerRootedAtPath: Preferences.logDirectory.path)
                    }
                    .font(.caption)
                }
            }
        }
    }

    /// A row with its small print under it.
    private func noted<Row: View>(_ text: String, @ViewBuilder _ row: () -> Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            row()
            note(text)
        }
    }

    /// A picker with long choices, which the form would cut short beside a long label: next to
    /// the label while that leaves it some room, else below it.
    private func widePicker<Choice: Hashable, Choices: View>(
        _ label: String, selection: Binding<Choice>, @ViewBuilder _ choices: () -> Choices
    ) -> some View {
        let picker = Picker(label, selection: selection, content: choices).labelsHidden().fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack {
                Text(label).frame(idealWidth: 180, maxWidth: .infinity, alignment: .leading)
                picker
            }
            VStack(alignment: .leading) {
                Text(label)
                picker
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// How many RDP certificates have been accepted, the list of them, and a way to forget them
/// all — after which every untrusted certificate is asked about again.
private struct RememberedCertificatesRow: View {
    var body: some View {
        let store = RDPCertificateTrust.DefaultsStore.shared
        RememberedRow(things: Remembered(
            count: t("Settings.CertRemembered"), title: t("Settings.CertSheetTitle"),
            empty: t("Settings.CertListEmpty"), forgetSelected: t("Settings.CertForgetSelected"),
            entries: store.entries, key: \.key, forget: store.forget, forgetAll: store.forgetAll,
            row: RememberedCertificateRow.init))
    }
}

/// The same for the servers of a protocol that may have the password without showing a
/// certificate, and for those that have shown one.
private struct RememberedServersRow: View {
    let servers: KnownServers
    let title: String
    /// What is said about one accepted without a certificate: the key of a text with the date.
    let accepted: String

    var body: some View {
        RememberedRow(things: Remembered(
            count: t("Settings.VNCServersRemembered"), title: title,
            empty: t("Settings.VNCServersEmpty"), forgetSelected: t("Settings.VNCServersForget"),
            entries: servers.entries, key: \.key, forget: servers.forget, forgetAll: servers.forgetAll,
            row: { RememberedServerRow(server: $0, accepted: accepted) }))
    }
}

/// What was remembered about servers, one entry for each: the texts around the list of them,
/// where they are kept, and how one is shown.
private struct Remembered<Entry, Row: View> {
    /// How many there are, with a %d.
    let count: String
    let title: String
    let empty: String
    let forgetSelected: String
    let entries: () -> [Entry]
    let key: KeyPath<Entry, String>
    let forget: (Set<String>) -> Void
    let forgetAll: () -> Void
    let row: (Entry) -> Row
}

/// How many of them there are, the list, and a way to forget them all.
private struct RememberedRow<Entry, Row: View>: View {
    let things: Remembered<Entry, Row>
    @State private var count: Int
    @State private var showingList = false

    init(things: Remembered<Entry, Row>) {
        self.things = things
        _count = State(initialValue: things.entries().count)
    }

    var body: some View {
        HStack {
            Text(String(format: things.count, count))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(t("Settings.CertShow")) { showingList = true }
                .disabled(count == 0)
            Button(t("Settings.CertForget")) {
                things.forgetAll()
                count = 0
            }
            .disabled(count == 0)
        }
        // One accepted while Settings is open counts too.
        .onAppear { count = things.entries().count }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in
            count = things.entries().count
        }
        .sheet(isPresented: $showingList) { RememberedList(things: things) }
    }
}

/// The list, to forget some of them: select them (⌘ and ⇧ as in Finder, ⌘A for all) and press
/// − or Delete.
private struct RememberedList<Entry, Row: View>: View {
    let things: Remembered<Entry, Row>
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [Entry]
    @State private var selection = Set<String>()
    @FocusState private var listFocused: Bool

    init(things: Remembered<Entry, Row>) {
        self.things = things
        _entries = State(initialValue: things.entries())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(things.title).font(.headline)
            List(entries, id: things.key, selection: $selection) { entry in
                things.row(entry)
            }
            .listStyle(.bordered)
            .focused($listFocused)
            .onDeleteCommand(perform: forgetSelected)
            .overlay {
                if entries.isEmpty {
                    Text(things.empty).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 240, idealHeight: 320)
            HStack {
                Button(action: forgetSelected) {
                    Image(systemName: "minus").frame(width: 22, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(selection.isEmpty)
                .help(things.forgetSelected)
                .accessibilityLabel(things.forgetSelected)
                Spacer()
                Button(t("Settings.CertDone")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .defaultFocus($listFocused, true)
        .onExitCommand { dismiss() }
        // One accepted while the list is open shows up in it.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in
            reload()
        }
    }

    private func forgetSelected() {
        guard !selection.isEmpty else { return }
        things.forget(selection)
        reload()
    }

    private func reload() {
        entries = things.entries()
        selection.formIntersection(entries.map { $0[keyPath: things.key] })
    }
}

/// One certificate: the server and port, who it was issued to, until when it is valid and
/// when it was trusted, and the start of its fingerprint (all of it on hover).
private struct RememberedCertificateRow: View {
    let entry: RDPCertificateTrust.RememberedCertificate

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.key)
            Text(details)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
            // The first eight bytes, enough to tell two certificates apart at a glance.
            Text(String(format: t("Settings.CertFingerprint"), String(entry.fingerprint.prefix(23)) + "…"))
                .font(.caption.monospaced()).foregroundStyle(.secondary)
                .help(entry.fingerprint)
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        guard let d = entry.details else { return t("Settings.CertOlder") }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        return String(format: t("Settings.CertIssued"), d.subject,
                      d.notAfter.map(df.string(from:)) ?? "?", df.string(from: d.trusted))
    }
}

/// One server: its address and port, and whether it has shown a certificate or was accepted
/// without one, and when.
private struct RememberedServerRow: View {
    let server: KnownServer
    let accepted: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(server.key)
            Text(details)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        return String(format: t(server.verified ? "Settings.VNCServerVerified" : accepted),
                      df.string(from: server.since))
    }
}
