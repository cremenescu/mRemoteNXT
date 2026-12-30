// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine
import MRNGCore

/// Settings › Saving › Connection files: the folder the configuration in the front window is
/// saved in. Choosing one moves that file there, together with what the app keeps under its
/// path; the other windows stay on their files. New configuration... and Open confCons.xml...
/// start in it, and with no file open anywhere, as after a reinstall, the confCons.xml already
/// in it opens.
@MainActor
enum ConnectionsFolder {
    /// The folder, when one is chosen and it is on this Mac now.
    static var url: URL? {
        let path = Preferences.shared.connectionsFolderPath
        guard !path.isEmpty else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        return exists(folder) ? folder : nil
    }

    static func exists(_ folder: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir) && dir.boolValue
    }

    /// Whether two paths name one folder, through a symbolic link or /private as well.
    static func same(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Choose... in Settings.
    static func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = t("Settings.SharedFolderChoose")
        panel.directoryURL = url ?? WindowRegistry.shared.frontModel?.fileURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        use(folder)
    }

    private static func use(_ folder: URL) {
        let prefs = Preferences.shared
        guard let model = WindowRegistry.shared.frontModel, let file = model.fileURL else {
            // Nothing to move.
            prefs.connectionsFolderPath = folder.path
            openIfNothingOpen()
            return
        }
        guard !same(file.deletingLastPathComponent(), folder) else {
            prefs.connectionsFolderPath = folder.path
            return
        }
        let target = folder.appendingPathComponent(file.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            askAboutExisting(target, for: model)
        } else {
            confirmMove(model, from: file, to: target)
        }
    }

    /// With no file open in any window: the confCons.xml in the folder opens.
    static func openIfNothingOpen() {
        guard let folder = url,
              !WindowRegistry.shared.models.contains(where: { $0.fileURL != nil }) else { return }
        let file = folder.appendingPathComponent("confCons.xml")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        WindowRouter.shared.present(url: file, preferring: WindowRegistry.shared.frontModel)
    }

    private static func confirmMove(_ model: AppModel, from file: URL, to target: URL) {
        let from = file.deletingLastPathComponent()
        let folder = target.deletingLastPathComponent()
        let alert = NSAlert()
        alert.messageText = String(format: t("Settings.MoveTitle"), file.lastPathComponent, folder.lastPathComponent)
        alert.informativeText = String(format: t("Settings.MoveBody"), tilde(from), tilde(folder),
                                       tilde(from.appendingPathComponent(FileBackups.folderName)))
        alert.addButton(withTitle: t("Settings.MoveButton"))
        alert.addCancelButton(withTitle: t("Delete.Cancel"))
        ask(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            move(model, from: file, to: target)
        }
    }

    /// The folder already holds a file of that name: open that one instead, or put the front
    /// window's file in its place. One open in another window can only be brought forward.
    private static func askAboutExisting(_ target: URL, for model: AppModel) {
        let folder = target.deletingLastPathComponent()
        let inUse = WindowRegistry.shared.model(withFile: target) != nil
        let alert = NSAlert()
        alert.messageText = String(format: t("Settings.MoveExistsTitle"), target.lastPathComponent,
                                   folder.lastPathComponent)
        alert.informativeText = t(inUse ? "Settings.MoveExistsInUse" : "Settings.MoveExistsBody")
        alert.addButton(withTitle: t("Settings.MoveExistsOpen"))
        if !inUse { alert.addButton(withTitle: t("Settings.MoveExistsReplace")) }
        alert.addCancelButton(withTitle: t("Delete.Cancel"))
        ask(alert) { response in
            if response == .alertFirstButtonReturn {
                Preferences.shared.connectionsFolderPath = folder.path
                WindowRouter.shared.present(url: target, preferring: nil)
            } else if response == .alertSecondButtonReturn, !inUse {
                replace(target, with: model)
            }
        }
    }

    /// The file already in the folder goes to the backups folder there, named as a copy of
    /// itself, and the front window's file takes its place.
    private static func replace(_ target: URL, with model: AppModel) {
        guard let file = model.fileURL else { return }
        let copy = FileBackups.copyURL(for: target, at: Date())
        do {
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: target, to: copy)
        } catch {
            fail(error.localizedDescription)
            return
        }
        move(model, from: file, to: target)
    }

    private static func move(_ model: AppModel, from file: URL, to target: URL) {
        let fm = FileManager.default
        do {
            // One deleted meanwhile is written in its new place instead.
            if fm.fileExists(atPath: file.path) { try fm.moveItem(at: file, to: target) }
        } catch {
            fail(error.localizedDescription)
            return
        }
        model.fileMoved(to: target)
        Preferences.shared.connectionsFolderPath = target.deletingLastPathComponent().path
        if !fm.fileExists(atPath: target.path) { model.save() }
    }

    private static func fail(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("Settings.MoveFailedTitle")
        alert.informativeText = message
        ask(alert) { _ in }
    }

    /// As a sheet over the window the click came from, Settings; on its own without one.
    private static func ask(_ alert: NSAlert, then handle: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window = NSApp.keyWindow, window.isVisible, window.attachedSheet == nil else {
            handle(alert.runModal())
            return
        }
        alert.beginSheetModal(for: window, completionHandler: handle)
    }

    private static func tilde(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// Settings › Saving › Connection files: the folder, Choose... and Show in Finder, and whether
/// the configuration in the front window is saved there.
struct ConnectionsFolderRow: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var registry = WindowRegistry.shared
    @State private var folderThere = true
    @State private var frontFile: URL?
    /// A disk that is ejected or comes back while Settings is open.
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var path: String { prefs.connectionsFolderPath }

    /// The front window's file, when it is in the folder.
    private var fileHere: URL? {
        guard let frontFile, !path.isEmpty,
              ConnectionsFolder.same(frontFile.deletingLastPathComponent(), URL(fileURLWithPath: path))
        else { return nil }
        return frontFile
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(t("Settings.FolderLabel"))
                Spacer()
                Text(path.isEmpty ? t("Settings.SharedFolderNone") : (path as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(path.isEmpty || folderThere ? Color.secondary : Color.red)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(path)
                Button(t("Settings.SharedFolderChoose")) { ConnectionsFolder.choose() }
                if !path.isEmpty {
                    Button(t("Settings.RevealLog")) { reveal() }
                        .disabled(!folderThere)
                }
            }
            note(t("Settings.ConFolderNote"), red: false)
            if !path.isEmpty, !folderThere {
                note(t("Settings.ConFolderMissing"), red: true)
            } else if let fileHere {
                note(String(format: t("Settings.ConFolderHolds"), fileHere.lastPathComponent), red: false)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: prefs.connectionsFolderPath) { refresh() }
        .onChange(of: registry.frontModel?.fileURL) { refresh() }
        .onReceive(tick) { _ in refresh() }
    }

    private func note(_ text: String, red: Bool) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(red ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func refresh() {
        folderThere = path.isEmpty || ConnectionsFolder.exists(URL(fileURLWithPath: path))
        frontFile = registry.frontModel?.fileURL
    }

    private func reveal() {
        if let fileHere, FileManager.default.fileExists(atPath: fileHere.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileHere])
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
        }
    }
}
