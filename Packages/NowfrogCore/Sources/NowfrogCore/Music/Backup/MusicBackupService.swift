import Foundation

/// State of the library backup shown in Settings (SF `BackupStatus`).
public struct MusicBackupStatus: Equatable, Sendable {
    /// Name of the chosen folder; nil without one.
    public var folderName: String?
    /// The chosen folder is written (confirmed, or after a restore). false without a folder.
    public var folderConfirmed: Bool
    /// Last successful backup (ms); nil if never.
    public var lastSuccessAt: Int64?
    /// Error of the last backup, if it failed (since the app started).
    public var lastError: String?
    public var folderSupported: Bool

    public init(folderName: String? = nil, folderConfirmed: Bool = false, lastSuccessAt: Int64? = nil, lastError: String? = nil,
                folderSupported: Bool = true) {
        self.folderName = folderName; self.folderConfirmed = folderConfirmed; self.lastSuccessAt = lastSuccessAt
        self.lastError = lastError; self.folderSupported = folderSupported
    }
}

/// `backupNow` with an empty library: nothing to save (Settings shows its own text).
public struct EmptyLibraryBackupError: LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

/// A backup or folder error with a message in the active language.
public struct MusicBackupFailure: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Library access, files and platform hooks of the backup service (the app passes the real ones, tests fakes).
public struct MusicBackupDeps: Sendable {
    public var setting: @Sendable (String) async throws -> String?
    /// Writes a device key without announcing a library change (the backup must not trigger itself).
    public var setSetting: @Sendable (String, String) async throws -> Void
    public var snapshot: @Sendable () async throws -> LibrarySnapshot
    /// Replaces the library with a validated backup and runs the after-restore steps (downloads, discovery, screens).
    public var restore: @Sendable (LibrarySnapshot) async throws -> Void
    /// The copy on the phone (`Documents/Music/library.json`, which travels with the nowfrog backup).
    public var writeLocalCopy: @Sendable (Data) async throws -> Void
    /// Writes a file in the bookmarked folder; returns a fresh bookmark when the old one is stale.
    public var writeFolderFile: @Sendable (_ bookmark: String, _ fileName: String, _ data: Data) async throws -> String?
    public var folderSupported: Bool
    public var translator: SFTranslator
    public var timers: AutoBackupTimers
    public var onError: @Sendable (Error) -> Void
    /// Every status change (backup done or failed, folder chosen, confirmed or removed).
    public var onChange: @Sendable () -> Void

    public init(setting: @escaping @Sendable (String) async throws -> String?,
                setSetting: @escaping @Sendable (String, String) async throws -> Void,
                snapshot: @escaping @Sendable () async throws -> LibrarySnapshot,
                restore: @escaping @Sendable (LibrarySnapshot) async throws -> Void,
                writeLocalCopy: @escaping @Sendable (Data) async throws -> Void,
                writeFolderFile: @escaping @Sendable (String, String, Data) async throws -> String?,
                folderSupported: Bool = true, translator: SFTranslator, timers: AutoBackupTimers = .system,
                onError: @escaping @Sendable (Error) -> Void = { _ in }, onChange: @escaping @Sendable () -> Void = {}) {
        self.setting = setting; self.setSetting = setSetting; self.snapshot = snapshot; self.restore = restore
        self.writeLocalCopy = writeLocalCopy; self.writeFolderFile = writeFolderFile; self.folderSupported = folderSupported
        self.translator = translator; self.timers = timers; self.onError = onError; self.onChange = onChange
    }
}

/// The library backup (SF `platform/backupService.ts`): the copy on the phone (always) and the copy in a folder the
/// user chose (only once confirmed), automatic (`AutoBackup` timing), manual, export and restore.
///
/// Folder confirmation: after a reinstall the user may pick again the iCloud folder that holds the only good backup.
/// Writing at once would replace it with the almost empty library, so a chosen folder is not written until the user
/// confirms ("the backup in the folder will be replaced") or restores a backup (the library is the good one again).
public actor MusicBackupService {
    public static let folderBookmarkKey = "backup.folderBookmark"
    public static let folderNameKey = "backup.folderName"
    /// "1" = the chosen folder may be overwritten (confirmed or restored).
    public static let folderConfirmedKey = "backup.folderConfirmed"
    public static let lastSuccessKey = "backup.lastSuccessAt"

    private let deps: MusicBackupDeps
    private var lastError: String?
    private var skippedEmpty = false
    private var auto: AutoBackup!

    private init(deps: MusicBackupDeps) { self.deps = deps }

    public static func create(_ deps: MusicBackupDeps) async -> MusicBackupService {
        let s = MusicBackupService(deps: deps)
        await s.start()
        return s
    }

    private func start() async {
        var lastRunAt: Int64?
        do {
            if let v = try await value(Self.lastSuccessKey), let n = Int64(v), n > 0 { lastRunAt = n }
        } catch { deps.onError(error) }
        auto = AutoBackup(backup: { [weak self] in try await self?.writeBackup() }, timers: deps.timers, lastRunAt: lastRunAt,
                          onError: deps.onError, translator: deps.translator)
    }

    private var tr: SFTranslator { deps.translator }

    /// A setting; "" (cleared key) counts as missing.
    private func value(_ key: String) async throws -> String? {
        let v = try await deps.setting(key)
        return v?.isEmpty == false ? v : nil
    }

    /// Writes the backup: the local copy always, the folder only when chosen and confirmed. An empty library is not
    /// written. Throws with a message in the active language when one of the two copies fails.
    private func writeBackup() async throws {
        skippedEmpty = false
        let startedAt = deps.timers.now()
        let data: Data
        do {
            let snapshot = try await deps.snapshot()
            if SpotifrogBackup.isEmpty(snapshot) {
                skippedEmpty = true
                return
            }
            data = SpotifrogBackup.serialize(snapshot, createdAt: Date(timeIntervalSince1970: Double(startedAt) / 1000))
        } catch {
            lastError = tr.t("backup.readFailed", ["detail": .string(error.localizedDescription)])
            deps.onChange()
            throw MusicBackupFailure(lastError ?? "")
        }
        var errors: [String] = []
        do { try await deps.writeLocalCopy(data) } catch {
            errors.append(tr.t("backup.localCopyFailed", ["detail": .string(error.localizedDescription)]))
        }
        let bookmark = try? await value(Self.folderBookmarkKey)
        let confirmed = (try? await value(Self.folderConfirmedKey)) == "1"
        if let bookmark, confirmed {
            do {
                // a stale bookmark still works but must be replaced by the fresh one
                if let fresh = try await deps.writeFolderFile(bookmark, SpotifrogBackup.fileName, data) {
                    try await deps.setSetting(Self.folderBookmarkKey, fresh)
                }
            } catch {
                let detail = SFParam.string(error.localizedDescription)
                if let name = try? await value(Self.folderNameKey) {
                    errors.append(tr.t("backup.folderFailed", ["name": .string(name), "detail": detail]))
                } else {
                    errors.append(tr.t("backup.folderFailedUnnamed", ["detail": detail]))
                }
            }
        }
        if !errors.isEmpty {
            lastError = tr.t("backup.failed", ["errors": .string(errors.joined(separator: "; "))])
            deps.onChange()
            throw MusicBackupFailure(lastError ?? "")
        }
        try await deps.setSetting(Self.lastSuccessKey, String(startedAt))
        lastError = nil
        deps.onChange()
    }

    // MARK: folder

    /// Remembers the folder the user picked (bookmark and name) NOT confirmed: it is not written until
    /// `confirmFolder` (or a restore).
    public func chooseFolder(bookmark: String, name: String) async throws {
        // the confirmation goes first: a new folder is never written without confirming
        try await deps.setSetting(Self.folderConfirmedKey, "")
        try await deps.setSetting(Self.folderBookmarkKey, bookmark)
        try await deps.setSetting(Self.folderNameKey, name)
        lastError = nil
        deps.onChange()
    }

    /// The user accepts to replace the backup in the folder ("Use This Folder"): confirm and back up at once. Throws
    /// without a folder or when the backup fails (the error also stays in `lastError`).
    public func confirmFolder() async throws {
        if try await value(Self.folderBookmarkKey) == nil { throw MusicBackupFailure(tr.t("backup.noFolder")) }
        try await deps.setSetting(Self.folderConfirmedKey, "1")
        deps.onChange()
        // an empty library is not written (no error: it will be at the first change)
        try await auto.runNow()
    }

    /// Forgets the chosen folder and its confirmation (the local copy stays).
    public func clearFolder() async throws {
        try await deps.setSetting(Self.folderConfirmedKey, "")
        try await deps.setSetting(Self.folderBookmarkKey, "")
        try await deps.setSetting(Self.folderNameKey, "")
        lastError = nil
        deps.onChange()
    }

    public func status() async throws -> MusicBackupStatus {
        let saved = try await value(Self.lastSuccessKey).flatMap { Int64($0) }
        let bookmark = try await value(Self.folderBookmarkKey)
        let confirmed = try await value(Self.folderConfirmedKey) == "1"
        return MusicBackupStatus(folderName: try await value(Self.folderNameKey), folderConfirmed: bookmark != nil && confirmed,
                                 lastSuccessAt: saved.flatMap { $0 > 0 ? $0 : nil }, lastError: lastError,
                                 folderSupported: deps.folderSupported)
    }

    // MARK: backup

    /// Back up now, ignoring the hourly limit (local copy; folder only when confirmed). Throws with a message in the
    /// active language when it fails or the library is empty.
    public func backupNow() async throws {
        try await auto.runNow()
        if skippedEmpty { throw EmptyLibraryBackupError(message: tr.t("backup.emptyLibrary")) }
    }

    /// The library (or a backed-up setting) changed: automatic backup.
    public func libraryChanged() async { await auto.changed() }

    /// App in background: back up now if a change is pending (within the hourly limit). Never throws.
    public func appBackground() async { await auto.flush() }

    // MARK: restore

    /// Reads and checks a backup file without touching the library: the data, or why the file is not good.
    public nonisolated func read(_ data: Data) -> Result<LibrarySnapshot, MusicBackupFailure> {
        switch SpotifrogBackup.parse(data) {
        case .success(let s): return .success(s)
        case .failure(let e): return .failure(MusicBackupFailure(SpotifrogBackup.message(for: e, deps.translator)))
        }
    }

    /// Restores already checked data. A failure leaves the library as it was and returns the reason. No automatic
    /// backup during the restore; when it works and a folder is chosen, the folder is confirmed.
    public func restore(_ snapshot: LibrarySnapshot) async -> Result<Void, MusicBackupFailure> {
        // no automatic backup during the restore (waits for the running one): the file just read stays untouched
        let resume = await auto.suspend()
        do {
            try await deps.restore(snapshot)
        } catch {
            deps.onError(error)
            await resume()
            return .failure(MusicBackupFailure(tr.t("backup.restoreFailed")))
        }
        // the library is the backup's again: the chosen folder may be overwritten
        if (try? await value(Self.folderBookmarkKey)) != nil {
            do { try await deps.setSetting(Self.folderConfirmedKey, "1") } catch { deps.onError(error) }
            deps.onChange()
        }
        await resume()
        return .success(())
    }

    /// Restores from the text of a file (parse, then restore).
    public func restore(file data: Data) async -> Result<Void, MusicBackupFailure> {
        switch read(data) {
        case .success(let s): return await restore(s)
        case .failure(let e): return .failure(e)
        }
    }

    /// The backup to share: file name with the local date and contents.
    public func exportFile() async throws -> (fileName: String, contents: Data) {
        let now = deps.timers.now()
        let date = Date(timeIntervalSince1970: Double(now) / 1000)
        let data = SpotifrogBackup.serialize(try await deps.snapshot(), createdAt: date)
        return ("spotifrog-backup-\(MusicExport.localDay(date)).json", data)
    }

    public func dispose() async { await auto.dispose() }
}

extension SpotifrogBackup {
    /// The reason a backup file cannot be restored, in the active language (SF parseBackup messages).
    public static func message(for e: BackupError, _ tr: SFTranslator) -> String {
        func damaged(_ what: String) -> String { tr.t("backup.invalid.damaged", ["detail": .string("\(e.path): \(what)")]) }
        switch e.reason {
        case .invalidJSON: return tr.t("backup.invalid.json")
        case .notABackup: return tr.t("backup.invalid.notBackup")
        case .badVersion: return tr.t("backup.invalid.version")
        case .newer(let v): return tr.t("backup.invalid.newer", ["version": .string(String(v))])
        case .badDate: return damaged(tr.t("backup.invalid.date"))
        case .notAnObject: return damaged(tr.t("backup.invalid.object"))
        case .notAList: return damaged(tr.t("backup.invalid.list"))
        case .notAString: return damaged(tr.t("backup.invalid.string"))
        case .emptyString: return damaged(tr.t("backup.invalid.emptyString"))
        case .notANumber: return damaged(tr.t("backup.invalid.number"))
        case .notABoolean: return damaged(tr.t("backup.invalid.boolean"))
        case .notStrings: return damaged(tr.t("backup.invalid.strings"))
        case .notAPositiveInteger: return damaged(tr.t("backup.invalid.positiveInteger"))
        case .duplicate(let k): return damaged(tr.t("backup.invalid.duplicate", ["key": .string(k)]))
        case .unknownTrack(let id): return damaged(tr.t("backup.invalid.unknownTrack", ["id": .string(id)]))
        }
    }
}
