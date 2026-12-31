// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine
import MRNGCore

/// The panels and the sheet of the settings file: the switch and Choose... in Settings ›
/// Saving, and File › Import Settings... and Export Settings....
@MainActor
enum SettingsFileUI {
    /// Where the panels open: the settings folder, else the connections folder, else that of
    /// the configuration in the frontmost window.
    static var suggestedFolder: URL? {
        let path = Preferences.shared.settingsFolderPath
        if !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            if SettingsFileStore.folderExists(for: SettingsFileStore.file(in: folder)) { return folder }
        }
        return ConnectionsFolder.url ?? WindowRegistry.shared.frontModel?.fileURL?.deletingLastPathComponent()
    }

    /// The switch, and Choose... beside the folder: asks for a folder and saves the settings
    /// there. A folder whose confSettings.xml holds other settings asks first whether to keep
    /// the current ones or import those. False when the settings are not being saved there
    /// (yet): the panel was cancelled, or that question is still open.
    @discardableResult
    static func chooseFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = t("Settings.SharedFolderChoose")
        if let dir = suggestedFolder { panel.directoryURL = dir }
        guard panel.runModal() == .OK, let folder = panel.url else { return false }
        let store = SettingsFileStore.shared
        let file = SettingsFileStore.file(in: folder)
        guard FileManager.default.fileExists(atPath: file.path) else {
            store.enable(folder: folder)
            return true
        }
        guard let doc = read(file) else { return false }
        let plan = SettingsImportPlan(doc)
        // The settings it holds are the ones in use: nothing to choose between.
        if plan.isEmpty {
            store.adopt(folder: folder)
            return true
        }
        present(doc, plan: plan, from: file, kind: .folder(folder))
        return false
    }

    static func exportSettings() {
        guard let url = askWhereToSave(name: nil) else { return }
        do {
            try SettingsFileStore.shared.export(to: url)
        } catch {
            alert(t("Settings.ExportFailedTitle"), error.localizedDescription)
        }
    }

    static func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let dir = suggestedFolder { panel.directoryURL = dir }
        guard panel.runModal() == .OK, let url = panel.url, let doc = read(url) else { return }
        // A confSettings.xml can be where the settings are saved from now on; a copy in a
        // backups folder, or a file of another name, is only read.
        let folder = url.deletingLastPathComponent()
        let prefs = Preferences.shared
        let savingThere = prefs.settingsFolderEnabled
            && URL(fileURLWithPath: prefs.settingsFolderPath).standardizedFileURL == folder.standardizedFileURL
        let offer = url.lastPathComponent.caseInsensitiveCompare(SettingsFile.defaultFileName) == .orderedSame
            && folder.lastPathComponent.caseInsensitiveCompare(FileBackups.folderName) != .orderedSame
            && !savingThere
        present(doc, plan: SettingsImportPlan(doc), from: url, kind: .menu(offersFolder: offer))
    }

    /// A settings file, or nil after saying why it could not be read.
    private static func read(_ url: URL) -> SettingsFile.Document? {
        // A settings file is a few kilobytes; anything near this size is something else.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 4 << 20, let data = try? Data(contentsOf: url),
              let doc = try? SettingsFile.read(data) else {
            alert(t("Settings.ImportFailedTitle"), String(format: t("Settings.ImportFailedBody"), url.lastPathComponent))
            return nil
        }
        return doc
    }

    private static func askWhereToSave(name: String?) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.xml]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = name ?? SettingsFile.defaultFileName
        if let dir = suggestedFolder { panel.directoryURL = dir }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    /// Kept while the sheet is up: neither the window nor its parent holds it.
    private static var sheetWindow: NSWindow?

    enum SheetKind {
        /// File › Import Settings...: whether to offer saving the settings in the file's folder.
        case menu(offersFolder: Bool)
        /// The folder chosen for the settings already holds others.
        case folder(URL)
    }

    /// The import sheet, over the frontmost window; on its own when there is none.
    private static func present(_ doc: SettingsFile.Document, plan: SettingsImportPlan, from url: URL,
                                kind: SheetKind) {
        // No close button when it stands alone: the buttons are the only ways out, so the
        // window is always let go of.
        let window = NSWindow(contentRect: .zero, styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.title = url.lastPathComponent
        let parent = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }.first {
            $0.isVisible && !$0.isSheet && $0.attachedSheet == nil && $0.canBecomeMain
        }
        let finish: (SettingsImportSheet.Choice) -> Void = { [weak window] choice in
            if let window {
                if let parent { parent.endSheet(window) } else { window.close() }
            }
            // Not while its own button is still handling the click.
            DispatchQueue.main.async { sheetWindow = nil }
            let store = SettingsFileStore.shared
            switch choice {
            case .cancel:
                break
            case .keepCurrent:
                // Written over the file, which goes to backups first.
                if case .folder(let folder) = kind { store.enable(folder: folder) }
            case .importIt(let keepSaving):
                // Importing this copy undoes the import.
                store.keepCurrent(besides: url)
                plan.apply()
                switch kind {
                case .folder(let folder): store.adopt(folder: folder)
                case .menu: if keepSaving { store.adopt(folder: url.deletingLastPathComponent()) }
                }
            }
        }
        let title: String
        var offersFolder = false, keepsCurrent = false
        switch kind {
        case .menu(let offers):
            title = String(format: t("Settings.ImportTitle"), url.lastPathComponent)
            offersFolder = offers
        case .folder(let folder):
            title = String(format: t("Settings.FolderHasSettingsTitle"), folder.lastPathComponent)
            keepsCurrent = true
        }
        let sheet = SettingsImportSheet(title: title, subtitle: subtitle(doc), plan: plan,
                                        offersKeepSaving: offersFolder, offersKeepCurrent: keepsCurrent,
                                        finish: finish)
        // Measured once and kept. An NSHostingController sized by .preferredContentSize asks
        // SwiftUI for its size again on every constraint pass, and while the sheet opened
        // that turned into passes without end, which AppKit stops with an exception.
        let hosting = NSHostingView(rootView: sheet.environmentObject(LanguageManager.shared))
        let size = hosting.fittingSize
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.setContentSize(size)
        sheetWindow = window
        if let parent {
            parent.beginSheet(window)
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    /// "Saved on December 12, 2026 at 10:41 AM by mRemoteNXT 0.10.0 (123)."
    private static func subtitle(_ doc: SettingsFile.Document) -> String? {
        guard let saved = doc.saved, let app = doc.app else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: LanguageManager.shared.language)
        f.dateStyle = .long
        f.timeStyle = .short
        return String(format: t("Settings.ImportSaved"), f.string(from: saved), app)
    }

    /// "today at 10:41" after "Saved": the relative words of the date are lowered, since
    /// they come in the middle of the sentence; a plain date is left as it is.
    static func savedWhen(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: LanguageManager.shared.language)
        f.dateStyle = .medium
        f.timeStyle = .short
        let plain = f.string(from: date)
        f.doesRelativeDateFormatting = true
        let relative = f.string(from: date)
        guard relative != plain, let first = relative.first else { return relative }
        return first.lowercased() + relative.dropFirst()
    }
}

/// Before an import: what will change, page by page, with the value now and the one in the
/// file, then what cannot be applied here and why.
struct SettingsImportSheet: View {
    enum Choice {
        case cancel
        /// The folder chosen for the settings holds others: write the current ones over them.
        case keepCurrent
        case importIt(keepSaving: Bool)
    }

    // Observed so every t(...) re-evaluates on a language change.
    @EnvironmentObject private var lang: LanguageManager
    let title: String
    let subtitle: String?
    let plan: SettingsImportPlan
    /// File › Import Settings... on a confSettings.xml: keep saving the settings in its folder.
    let offersKeepSaving: Bool
    /// The folder chosen for the settings already holds some.
    let offersKeepCurrent: Bool
    let finish: (Choice) -> Void
    @State private var keepSaving = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            if plan.isEmpty {
                Text(t("Settings.ImportSame"))
            } else {
                SettingsImportList(plan: plan)
            }
            if offersKeepSaving {
                Toggle(t("Settings.ImportKeepSaving"), isOn: $keepSaving)
                    .toggleStyle(.checkbox)
            }
            HStack {
                Spacer()
                Button(t("Delete.Cancel")) { finish(.cancel) }
                    .keyboardShortcut(.cancelAction)
                if offersKeepCurrent {
                    Button(t("Settings.FolderKeepMine")) { finish(.keepCurrent) }
                }
                Button(t("Settings.ImportButton")) { finish(.importIt(keepSaving: offersKeepSaving && keepSaving)) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}

/// The changes as a table: Setting, Now, In the file, under the title of each page.
private struct SettingsImportList: View {
    let plan: SettingsImportPlan
    private static let valueWidth: CGFloat = 150
    private static let maxHeight: CGFloat = 290

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cell(t("Settings.ImportColSetting")).frame(maxWidth: .infinity, alignment: .leading)
                cell(t("Settings.ImportColNow")).frame(width: Self.valueWidth, alignment: .leading)
                cell(t("Settings.ImportColFile")).frame(width: Self.valueWidth, alignment: .leading)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
            Divider()
            // Measured rather than left to the ScrollView, which would take all the height a
            // sheet offers it, or none.
            if estimatedHeight > Self.maxHeight {
                ScrollView { rows }.frame(height: Self.maxHeight)
            } else {
                rows
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private var estimatedHeight: CGFloat {
        let changed = plan.groups.reduce(0) { $0 + $1.rows.count }
        let titles = plan.groups.count + (plan.skipped.isEmpty ? 0 : 1)
        return CGFloat(titles) * 26 + CGFloat(changed) * 22 + CGFloat(plan.skipped.count) * 36
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(plan.groups) { group in
                title(group.title)
                ForEach(group.rows) { row($0) }
            }
            if !plan.skipped.isEmpty {
                title(t("Settings.ImportNotApplied"))
                ForEach(plan.skipped) { row($0) }
            }
        }
        .padding(.bottom, 4)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ r: SettingsImportPlan.Row) -> some View {
        let applied = r.why == nil
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(r.label).foregroundStyle(applied ? .primary : .secondary)
                if let why = r.why {
                    Text(why).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            value(r.now, primary: false)
            value(r.file, primary: applied)
        }
        .font(.system(size: 12))
        .padding(.vertical, 3)
    }

    private func value(_ text: String, primary: Bool) -> some View {
        Text(text)
            .foregroundStyle(primary ? .primary : .secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(text)
            .padding(.horizontal, 8)
            .frame(width: Self.valueWidth, alignment: .leading)
    }

    private func cell(_ text: String) -> some View {
        Text(text).padding(.horizontal, 8)
    }
}

/// Settings › Saving: the folder the settings are saved in, when they were last written
/// there, or why they could not be.
struct SettingsFolderRow: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var store = SettingsFileStore.shared
    @State private var folderThere = true
    @State private var written: Date?
    /// A disk that is ejected or comes back while Settings is open.
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var url: URL {
        SettingsFileStore.file(in: URL(fileURLWithPath: prefs.settingsFolderPath, isDirectory: true))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(t("Settings.FolderLabel"))
                Spacer()
                Text((prefs.settingsFolderPath as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(folderThere ? Color.secondary : Color.red)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(prefs.settingsFolderPath)
                Button(t("Settings.SharedFolderChoose")) { SettingsFileUI.chooseFolder() }
                Button(t("Settings.RevealLog")) { reveal() }
                    .disabled(!folderThere)
            }
            status
        }
        .onAppear(perform: refresh)
        .onChange(of: store.writes) { refresh() }
        .onChange(of: prefs.settingsFolderPath) { refresh() }
        .onReceive(tick) { _ in refresh() }
    }

    @ViewBuilder private var status: some View {
        if !folderThere {
            note(t("Settings.SettingsFileMissing"), red: true)
        } else if case .failed(let reason) = store.problem {
            note(String(format: t("Settings.SettingsFileFailed"), reason), red: true)
        } else if let written {
            note(String(format: t("Settings.SettingsFileSaved"), SettingsFileUI.savedWhen(written)), red: false)
        }
    }

    private func note(_ text: String, red: Bool) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(red ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func refresh() {
        folderThere = SettingsFileStore.folderExists(for: url)
        written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        // The folder is back: write now what waited for it.
        if folderThere, store.problem == .folderMissing { store.retryIfWaiting() }
    }

    private func reveal() {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
        }
    }
}
