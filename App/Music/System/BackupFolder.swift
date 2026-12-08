import Foundation

/// Errors of the backup folder, with the text in the active language (SF `backupFolder.ts` nativeErrorMessage).
enum BackupFolderError: LocalizedError {
    case access
    case bookmarkInvalid
    case notFound
    case bookmarkCreate(String)
    case fileName
    case write(String)

    var errorDescription: String? {
        switch self {
        case .access: return SFText.t("backup.folder.access")
        case .bookmarkInvalid: return SFText.t("backup.folder.bookmarkInvalid")
        case .notFound: return SFText.t("backup.folder.notFound")
        case .bookmarkCreate(let d): return SFText.t("backup.folder.bookmarkCreate", ["detail": .string(d)])
        case .fileName: return SFText.t("backup.folder.fileName")
        case .write(let d): return SFText.t("backup.folder.write", ["detail": .string(d)])
        }
    }
}

/// The backup folder the user chose (e.g. iCloud Drive), remembered with a bookmark (SF
/// `modules/system-views/ios/BackupFolder.swift`). No entitlement needed (free Apple ID, SideStore).
/// `startAccessingSecurityScopedResource()` returns false for folders that do not need it (the app's own Documents):
/// not an error; access is closed only if it was opened, and a real lack of access makes the write fail.
enum BackupFolder {
    /// Bookmark (base64) and visible name of the folder just picked.
    nonisolated static func selection(for url: URL) throws -> (bookmark: String, name: String) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw BackupFolderError.bookmarkCreate(error.localizedDescription)
        }
        return (data.base64EncodedString(), displayName(of: url))
    }

    /// Writes `data` into `fileName` in the folder, replacing it atomically. Returns a fresh bookmark when the old one is
    /// stale (it still works but must be replaced).
    nonisolated static func write(bookmark: String, fileName: String, data: Data) throws -> String? {
        if fileName.isEmpty || fileName == "." || fileName == ".." || fileName.contains("/") || fileName.contains(":") {
            throw BackupFolderError.fileName
        }
        let resolved = try resolve(bookmark)
        let folder = resolved.url
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        var fresh: String?
        if resolved.isStale {
            // recreated while access is open; if it fails the old bookmark keeps working and it is tried again next time
            fresh = (try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))?.base64EncodedString()
        }
        let target = folder.appendingPathComponent(fileName, isDirectory: false)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do { try data.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw failure(error, accessing: accessing) }
        return fresh
    }

    private nonisolated static func resolve(_ bookmark: String) throws -> (url: URL, isStale: Bool) {
        guard let data = Data(base64Encoded: bookmark) else { throw BackupFolderError.bookmarkInvalid }
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            return (url, stale)
        } catch {
            throw BackupFolderError.notFound
        }
    }

    /// Without security-scoped access, a permission error means the folder is out of reach: choose it again.
    private nonisolated static func failure(_ error: Error, accessing: Bool) -> BackupFolderError {
        let ns = error as NSError
        let denied = (ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError))
            || (ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)))
        if !accessing && denied { return .access }
        return .write(error.localizedDescription)
    }

    private nonisolated static func displayName(of url: URL) -> String {
        (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
    }
}
