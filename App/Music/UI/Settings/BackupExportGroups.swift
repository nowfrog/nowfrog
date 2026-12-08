import NowfrogCore
import SwiftUI
import UniformTypeIdentifiers

/// One Settings operation at a time (SF settings.tsx `run`): the rows turn off, the running one shows a spinner; an
/// unexpected error is logged and shown as "Operation Failed".
@MainActor
@Observable
final class SettingsOperations {
    enum Kind { case folder, backup, restore, exportBackup, playlists, historyCsv, historyJson, dislikes }
    private(set) var busy: Kind?

    func run(_ kind: Kind, toast: ToastCenter, _ task: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = kind
        Task {
            do { try await task() } catch {
                toast.show(SFText.t("settings.operationFailed"), symbol: "exclamationmark.triangle")
            }
            busy = nil
        }
    }
}

/// Wait for a picker or an alert to finish closing before presenting the next one (SF afterDismissal, 450 ms).
@MainActor
func afterSettingsDismissal() async { try? await Task.sleep(for: .milliseconds(450)) }

/// A button row in the accent colour (red when destructive) with a spinner while busy (SF GroupedList ActionRow).
struct SettingsActionRow: View {
    let label: String
    var symbol: String?
    var destructive = false
    var chevron = false
    var busy = false
    var disabled = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let symbol { Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(destructive ? color : SFTheme.accent(scheme)) }
                Text(label).font(.sf(16, weight: .semibold)).foregroundStyle(color).lineLimit(2)
                    .opacity(disabled && !busy ? 0.4 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if busy { ProgressView() }
                if chevron && !busy {
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(SFTheme.secondaryText(scheme))
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(disabled)
    }

    private var color: Color {
        if destructive { return scheme == .dark ? Color(hex: 0xFF453A) : Color(hex: 0xFF3B30) }
        return chevron ? SFTheme.text(scheme) : SFTheme.accent(scheme)
    }
}

/// Backup (SF settings.tsx Backup group): folder state with Turn On, Choose / Remove Folder, Back Up Now, last backup,
/// Restore from File…, Export Backup….
struct BackupGroup: View {
    let ui: MusicUI
    let ops: SettingsOperations
    @State private var status: MusicBackupStatus?
    @State private var readAt: Int64 = 0
    @State private var picker: PickKind?
    @State private var alert: BackupAlert?
    @Environment(\.colorScheme) private var scheme

    private enum PickKind { case folder, file }

    private enum BackupAlert: Identifiable {
        case useFolder
        case cantRestore(String)
        case replace(LibrarySnapshot)
        case restoreFailed(String)
        case failed(String)
        var id: String {
            switch self {
            case .useFolder: "use"
            case .cantRestore(let r): "cant:\(r)"
            case .replace: "replace"
            case .restoreFailed(let r): "restore:\(r)"
            case .failed(let r): "failed:\(r)"
            }
        }
    }

    private var backup: MusicBackupService { ui.music.backup }
    private var disabled: Bool { ops.busy != nil }
    private static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    var body: some View {
        Section {
            folderRow
            if status?.folderSupported ?? true {
                SettingsActionRow(label: SFText.t("settings.backup.chooseFolder"), busy: ops.busy == .folder, disabled: disabled) { chooseFolder() }
            }
            if status?.folderName != nil {
                SettingsActionRow(label: SFText.t("settings.backup.removeFolder"), destructive: true, disabled: disabled) { removeFolder() }
            }
            SettingsActionRow(label: SFText.t("settings.backup.runNow"), busy: ops.busy == .backup, disabled: disabled) { backupNow() }
            VStack(alignment: .leading, spacing: 2) {
                Text(lastBackup).font(.sf(15)).foregroundStyle(SFTheme.secondaryText(scheme)).lineLimit(2)
                if status?.lastError != nil {
                    Text(SFText.t("settings.backup.lastFailed")).font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme))
                }
            }
            .accessibilityElement(children: .combine)
            SettingsActionRow(label: SFText.t("settings.backup.restoreFromFile"), busy: ops.busy == .restore, disabled: disabled) { restore() }
            SettingsActionRow(label: SFText.t("settings.backup.exportBackup"), busy: ops.busy == .exportBackup, disabled: disabled) { exportBackup() }
        } header: {
            Text(SFText.t("settings.backup.title").uppercased()).font(.sf(13, weight: .semibold))
        } footer: {
            Text(SFText.t((status?.folderSupported ?? true) ? "settings.backup.footer" : "settings.backup.footerUnsupported"))
                .font(.sf(13)).lineSpacing(2)
        }
        .task(id: ui.music.backupVersion) {
            status = try? await backup.status()
            readAt = Self.nowMs
        }
        .fileImporter(isPresented: Binding(get: { picker != nil }, set: { if !$0 { picker = nil } }),
                      allowedContentTypes: picker == .folder ? [.folder] : [.json]) { result in
            let kind = picker
            picker = nil
            switch kind {
            case .folder: picked(folder: result)
            case .file: picked(file: result)
            case nil: break
            }
        }
        .alert(alertTitle, isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } }), presenting: alert) { a in
            alertButtons(a)
        } message: { a in
            alertMessage(a)
        }
    }

    @ViewBuilder private var folderRow: some View {
        if let name = status?.folderName, status?.folderConfirmed == false {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.sf(16, weight: .semibold)).lineLimit(2)
                    Text(SFText.t("settings.backup.inactive")).font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { alert = .useFolder } label: {
                    Text(SFText.t("settings.backup.activate")).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(SFTheme.accent(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .opacity(disabled ? 0.7 : 1)
            }
        } else {
            LabeledContent {
                Text(status.map { $0.folderName ?? SFText.t("settings.backup.noFolder") } ?? "…").lineLimit(1)
            } label: {
                HStack(spacing: 12) {
                    if status?.folderName != nil { Image(systemName: "folder.fill").font(.system(size: 18)).foregroundStyle(SFTheme.accent(scheme)) }
                    Text(SFText.t("settings.backup.folder")).font(.sf(16, weight: .semibold))
                }
            }
        }
    }

    private var lastBackup: String {
        guard let status else { return SFText.t("settings.backup.lastBackup", ["when": "…"]) }
        let when = status.lastSuccessAt.map { SettingsLabels.lastBackup($0, now: readAt, SFText.translator) }
            ?? SFText.t("settings.backup.lastBackupNever")
        return SFText.t("settings.backup.lastBackup", ["when": .string(when)])
    }

    // MARK: actions

    private func chooseFolder() {
        guard ops.busy == nil else { return }
        picker = .folder
    }

    private func picked(folder result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            if case .failure = result { ui.toast.show(SFText.t("settings.backup.cantChooseFolder"), symbol: "exclamationmark.triangle") }
            return
        }
        ops.run(.folder, toast: ui.toast) {
            let selection: (bookmark: String, name: String)
            do { selection = try BackupFolder.selection(for: url) } catch {
                ui.toast.show(SFText.t("settings.backup.cantChooseFolder"), symbol: "exclamationmark.triangle")
                return
            }
            try await backup.chooseFolder(bookmark: selection.bookmark, name: selection.name)
            // the alert after the picker has closed; meanwhile the rows stay off
            await afterSettingsDismissal()
            alert = .useFolder
        }
    }

    private func confirmFolder() {
        ops.run(.folder, toast: ui.toast) {
            do {
                try await backup.confirmFolder()
                ui.toast.show(SFText.t("settings.backup.folderActive"))
            } catch {
                await afterSettingsDismissal()
                alert = .failed(error.localizedDescription)
            }
        }
    }

    private func removeFolder() {
        ops.run(.folder, toast: ui.toast) {
            do { try await backup.clearFolder() } catch {
                ui.toast.show(SFText.t("settings.backup.cantRemoveFolder"), symbol: "exclamationmark.triangle")
            }
        }
    }

    private func backupNow() {
        ops.run(.backup, toast: ui.toast) {
            do {
                try await backup.backupNow()
                // with the folder chosen but not active only the copy on the phone was written
                let after = try? await backup.status()
                ui.toast.show(SettingsLabels.backupDone(status: after, SFText.translator))
            } catch is EmptyLibraryBackupError {
                ui.toast.show(SFText.t("settings.backup.emptyLibrary"), symbol: "tray")
            } catch {
                alert = .failed(error.localizedDescription)
            }
        }
    }

    /// "Restore from File…": picker, read and check, then the confirmation only for a valid file.
    private func restore(afterAlert: Bool = false) {
        guard ops.busy == nil else { return }
        if afterAlert {
            Task {
                await afterSettingsDismissal()
                picker = .file
            }
        } else {
            picker = .file
        }
    }

    private func picked(file result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            if case .failure = result { ui.toast.show(SFText.t("settings.backup.cantOpenFile"), symbol: "exclamationmark.triangle") }
            return
        }
        ops.run(.restore, toast: ui.toast) {
            let data: Data
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                data = try Data(contentsOf: url)
            } catch {
                ui.toast.show(SFText.t("settings.backup.cantOpenFile"), symbol: "exclamationmark.triangle")
                return
            }
            // a big history takes a moment to check: off the main thread
            let service = backup
            let read = await Task.detached(priority: .userInitiated) { service.read(data) }.value
            await afterSettingsDismissal()
            switch read {
            case .failure(let e): alert = .cantRestore(e.message)
            case .success(let snapshot): alert = .replace(snapshot)
            }
        }
    }

    private func doRestore(_ snapshot: LibrarySnapshot) {
        ops.run(.restore, toast: ui.toast) {
            switch await backup.restore(snapshot) {
            case .success: ui.toast.show(SFText.t("settings.backup.restored"))
            case .failure(let e):
                await afterSettingsDismissal()
                alert = .restoreFailed(e.message)
            }
        }
    }

    private func exportBackup() {
        ops.run(.exportBackup, toast: ui.toast) {
            do {
                let file = try await backup.exportFile()
                MusicShare.share(file.fileName, file.contents, toast: ui.toast)
            } catch {
                ui.toast.show(SFText.t("settings.backup.exportFailed"), symbol: "exclamationmark.triangle")
            }
        }
    }

    // MARK: alerts

    private var alertTitle: String {
        switch alert {
        case .useFolder: SFText.t("settings.backup.useFolder.title")
        case .cantRestore: SFText.t("settings.backup.cantRestoreFile")
        case .replace: SFText.t("settings.backup.replaceConfirm.title")
        case .restoreFailed: SFText.t("settings.backup.restoreFailed")
        case .failed: SFText.t("settings.backup.failed")
        case nil: ""
        }
    }

    @ViewBuilder private func alertButtons(_ a: BackupAlert) -> some View {
        switch a {
        case .useFolder:
            Button(SFText.t("settings.backup.restoreFirst")) { restore(afterAlert: true) }
            Button(SFText.t("settings.backup.useFolder.confirm")) { confirmFolder() }.keyboardShortcut(.defaultAction)
            // the folder stays chosen but not active
            Button(SFText.t("common.cancel"), role: .cancel) {}
        case .replace(let snapshot):
            Button(SFText.t("common.cancel"), role: .cancel) {}
            Button(SFText.t("settings.backup.replace"), role: .destructive) { doRestore(snapshot) }
        case .cantRestore, .restoreFailed, .failed:
            Button(SFText.t("common.ok"), role: .cancel) {}
        }
    }

    @ViewBuilder private func alertMessage(_ a: BackupAlert) -> some View {
        switch a {
        case .useFolder: Text(SFText.t("settings.backup.useFolder.message"))
        case .replace: Text(SFText.t("settings.backup.replaceConfirm.message"))
        case .cantRestore(let r), .restoreFailed(let r), .failed(let r): Text(r)
        }
    }
}

/// Export (SF settings.tsx Export group): all playlists in one JSON (Liked first), listening history as CSV or JSON,
/// each shared with the iOS share sheet.
struct ExportGroup: View {
    let ui: MusicUI
    let ops: SettingsOperations

    private var disabled: Bool { ops.busy != nil }

    var body: some View {
        Section {
            SettingsActionRow(label: SFText.t("settings.export.allPlaylists"), busy: ops.busy == .playlists, disabled: disabled) { exportPlaylists() }
            SettingsActionRow(label: SFText.t("settings.export.historyCsv"), busy: ops.busy == .historyCsv, disabled: disabled) { exportHistory(.csv) }
            SettingsActionRow(label: SFText.t("settings.export.historyJson"), busy: ops.busy == .historyJson, disabled: disabled) { exportHistory(.json) }
        } header: {
            Text(SFText.t("settings.export.title").uppercased()).font(.sf(13, weight: .semibold))
        } footer: {
            Text(SFText.t("settings.export.footer")).font(.sf(13)).lineSpacing(2)
        }
    }

    private func exportPlaylists() {
        let library = ui.music.library
        ops.run(.playlists, toast: ui.toast) {
            var entries: [(name: String, tracks: [Track])]
            do {
                entries = [(SFText.t("tabs.liked"), try await library.likedTracks())]
                for p in try await library.listPlaylists() {
                    entries.append((p.name, try await library.playlistTracks(p.id)))
                }
            } catch {
                ui.toast.show(SFText.t("settings.export.readFailed"), symbol: "exclamationmark.triangle")
                return
            }
            let now = Date()
            let text = MusicExport.playlistsJson(entries, exportedAt: now)
            MusicShare.share(MusicExport.playlistsFileName(now), text, toast: ui.toast)
        }
    }

    private func exportHistory(_ format: HistoryExport.Format) {
        let library = ui.music.library
        ops.run(format == .csv ? .historyCsv : .historyJson, toast: ui.toast) {
            let file: (fileName: String, contents: String)
            do {
                // years of history: built off the main thread
                file = try await Task.detached(priority: .userInitiated) {
                    try await HistoryExport.export(page: { after, limit in try await library.exportHistoryPage(afterId: after, limit: limit) },
                                                   format: format, now: Date())
                }.value
            } catch {
                ui.toast.show(SFText.t("settings.export.historyFailed"), symbol: "exclamationmark.triangle")
                return
            }
            MusicShare.share(file.fileName, file.contents, toast: ui.toast)
        }
    }
}
