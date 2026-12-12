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
    /// Where the panels open: the settings file's folder, else that of the configuration in
    /// the frontmost window.
    static var suggestedFolder: URL? {
        let path = Preferences.shared.settingsFilePath
        if !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if SettingsFileStore.folderExists(for: url) { return url.deletingLastPathComponent() }
        }
        return WindowRegistry.shared.frontModel?.fileURL?.deletingLastPathComponent()
    }

    /// The switch, and Choose... beside the file: asks where, then writes there at once.
    /// False when the panel was cancelled.
    @discardableResult
    static func chooseFile() -> Bool {
        let path = Preferences.shared.settingsFilePath
        guard let url = askWhereToSave(name: path.isEmpty ? nil : (path as NSString).lastPathComponent)
        else { return false }
        SettingsFileStore.shared.enable(at: url)
        return true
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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A settings file is a few kilobytes; anything near this size is something else.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 4 << 20, let data = try? Data(contentsOf: url),
              let doc = try? SettingsFile.read(data) else {
            alert(t("Settings.ImportFailedTitle"), String(format: t("Settings.ImportFailedBody"), url.lastPathComponent))
            return
        }
        present(doc, from: url)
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

    /// The import sheet, over the frontmost window; on its own when there is none.
    private static func present(_ doc: SettingsFile.Document, from url: URL) {
        let plan = SettingsImportPlan(doc)
        // No close button when it stands alone: Cancel and Import are the only ways out, so
        // the window is always let go of.
        let window = NSWindow(contentRect: .zero, styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.title = url.lastPathComponent
        let parent = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }.first {
            $0.isVisible && !$0.isSheet && $0.attachedSheet == nil && $0.canBecomeMain
        }
        let finish: (Bool, Bool) -> Void = { [weak window] importIt, keepSaving in
            if let window {
                if let parent { parent.endSheet(window) } else { window.close() }
            }
            // Not while its own button is still handling the click.
            DispatchQueue.main.async { sheetWindow = nil }
            guard importIt else { return }
            SettingsFileStore.shared.keepCurrent(besides: url)
            plan.apply()
            if keepSaving { SettingsFileStore.shared.adopt(url) }
        }
        let sheet = SettingsImportSheet(fileName: url.lastPathComponent, subtitle: subtitle(doc),
                                        plan: plan, finish: finish)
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
    // Observed so every t(...) re-evaluates on a language change.
    @EnvironmentObject private var lang: LanguageManager
    let fileName: String
    let subtitle: String?
    let plan: SettingsImportPlan
    let finish: (_ importIt: Bool, _ keepSaving: Bool) -> Void
    @State private var keepSaving = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(String(format: t("Settings.ImportTitle"), fileName))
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
            Toggle(t("Settings.ImportKeepSaving"), isOn: $keepSaving)
                .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button(t("Delete.Cancel")) { finish(false, false) }
                    .keyboardShortcut(.cancelAction)
                Button(t("Settings.ImportButton")) { finish(true, keepSaving) }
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

/// Settings › Saving: where the settings file is, when it was last written, or why it could
/// not be.
struct SettingsFileRow: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var store = SettingsFileStore.shared
    @State private var folderThere = true
    @State private var written: Date?
    /// A disk that is ejected or comes back while Settings is open.
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var url: URL { URL(fileURLWithPath: prefs.settingsFilePath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(t("Settings.SettingsFileLocation"))
                Spacer()
                Text((prefs.settingsFilePath as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(prefs.settingsFilePath)
                Button(t("Settings.SharedFolderChoose")) { SettingsFileUI.chooseFile() }
                Button(t("Settings.RevealLog")) { reveal() }
                    .disabled(!folderThere)
            }
            status
        }
        .onAppear(perform: refresh)
        .onChange(of: store.writes) { refresh() }
        .onChange(of: prefs.settingsFilePath) { refresh() }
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
