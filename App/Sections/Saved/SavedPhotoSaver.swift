import Foundation
import NowfrogCore

/// Claude's `photos_send_to` with target "saved": each original (from Google Drive, as the Photos screen sends them)
/// becomes one Saved item, with its file name, through `SavedModel.importFile` like any shared photo or video.
@MainActor
final class SavedPhotoSaver: PhotoSaving {
    weak var photos: PhotosModel?
    weak var saved: SavedModel?

    nonisolated func save(photoIDs: [String]) async throws -> String? {
        try await saveOnMain(photoIDs)
    }

    private func saveOnMain(_ ids: [String]) async throws -> String? {
        guard let photos, let saved else { throw ClaudeCommandError.failed("Saved is not ready") }
        if photos.photos.isEmpty { await photos.refresh() }
        guard photos.originals.connected else {
            throw ClaudeCommandError.failed(GoogleDriveError.notConnected.errorDescription ?? "Connect Google Drive in Photos")
        }
        var added = 0
        var problems: [String] = []
        for id in ids {
            guard let p = photos.photo(id) else {
                problems.append("\(id): not found")
                continue
            }
            do {
                // the original under its own name (the cache keeps it under the photo's id)
                let name = p.fileName
                let copy: URL
                if p.isVideo {
                    let cached = try await photos.originals.file(for: p)
                    copy = try await Task.detached(priority: .userInitiated) { try SavedImport.named(cached, name) }.value
                } else {
                    let data = try await photos.originals.data(for: p)
                    copy = try await Task.detached(priority: .userInitiated) { try SavedImport.write(data, named: name) }.value
                }
                defer { SavedImport.discard(copy) }
                try await saved.importFile(copy, title: nil, origin: .claude, refresh: false)
                added += 1
            } catch let e as GoogleDriveError {
                problems.append("\(p.fileName): \(e.errorDescription ?? "Google Drive failed")")
            } catch {
                problems.append("\(p.fileName): \(error.localizedDescription)")
            }
        }
        await saved.refreshStats()
        guard added > 0 else { throw ClaudeCommandError.failed(problems.isEmpty ? "Nothing saved" : problems.joined(separator: "; ")) }
        saved.toast = added == 1 ? "Claude saved 1 photo to Saved" : "Claude saved \(added) photos to Saved"
        let line = "Saved \(added) of \(ids.count) to Saved"
        return problems.isEmpty ? line : line + ". Not saved: " + problems.joined(separator: "; ")
    }
}
