import Foundation

/// Where Claude (or the app's own Send action) sends photos.
public enum PhotoSendTarget: String, Codable, Sendable, CaseIterable {
    case exploreit, smileai, social
}

public struct PhotoSendRequest: Codable, Sendable, Equatable {
    public var photoIDs: [String]
    public var target: PhotoSendTarget
    public var text: String?

    public init(photoIDs: [String], target: PhotoSendTarget, text: String?) {
        self.photoIDs = photoIDs
        self.target = target
        self.text = text
    }
}

/// Sends originals (from Google Drive) to another section; implemented by the app. Throws with a readable reason.
public protocol PhotoSending: Sendable {
    func send(_ request: PhotoSendRequest) async throws -> String?
}

/// Keeps originals (from Google Drive) in Library › Saved, one item each; implemented by the app. Throws with a
/// readable reason.
public protocol PhotoSaving: Sendable {
    func save(photoIDs: [String]) async throws -> String?
}

// MARK: - Photos

private struct PhotoIDsArgs: Decodable {
    let photoIds: [String]
    let favorite: Bool?
}

private struct PhotoTitleArgs: Decodable {
    let photoId: String
    let title: String?
    let caption: String?
}

private struct PhotoAlbumArgs: Decodable {
    let albumId: String
    let name: String?
    let photoIds: [String]?
    let photoId: String?
}

private struct PhotoPersonArgs: Decodable {
    let cluster: Int
    let name: String
}

private struct PhotoEditArgs: Decodable {
    let photoId: String
    let date: String?
    let lat: Double?
    let lon: Double?
    let degrees: Int?
}

private struct PhotoSendArgs: Decodable {
    let target: String
    let photoIds: [String]
    let text: String?
}

extension ClaudeCommandHandlers {
    /// Splits ids into the ones the manifest knows and a note about the others (all known when no manifest is loaded).
    fileprivate static func known(_ ids: [String], _ store: PhotoLibraryStore) async -> ([String], String?) {
        var seen: Set<String> = []
        let unique = ids.filter { seen.insert($0).inserted }
        guard let known = await store.knownIDs() else { return (unique, nil) }
        let ok = unique.filter { known.contains($0) }
        let bad = unique.filter { !known.contains($0) }
        return (ok, bad.isEmpty ? nil : "skipped unknown photos: " + bad.joined(separator: ", "))
    }

    fileprivate static func albumCall(_ store: PhotoLibraryStore, _ body: @Sendable (inout PhotoLibraryState) throws -> Void) async throws {
        do {
            try await store.update(body)
        } catch let e as PhotoLibraryError {
            throw ClaudeCommandError.failed(e.errorDescription ?? "album change failed")
        }
    }

    /// The photo, when the loaded manifest knows it and it is not deleted.
    fileprivate static func editable(_ id: String, _ store: PhotoLibraryStore, _ editor: (any PhotoEditing)?) async throws -> any PhotoEditing {
        let (ids, _) = await ClaudeCommandHandlers.known([id], store)
        guard !ids.isEmpty, !(await store.state().isDeleted(id)) else { throw ClaudeCommandError.missing("photo") }
        guard let editor else { throw ClaudeCommandError.failed("Editing photos is not available on this device") }
        return editor
    }

    fileprivate static func editCall(_ body: () async throws -> String?) async throws -> String? {
        do {
            return try await body()
        } catch let e as PhotoEditError {
            throw ClaudeCommandError.failed(e.errorDescription ?? "edit failed")
        }
    }

    static func photos(_ store: PhotoLibraryStore, sender: (any PhotoSending)?,
                       deleter: (any PhotoDeleting)? = nil, saver: (any PhotoSaving)? = nil,
                       editor: (any PhotoEditing)? = nil) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        // Edits (non-destructive, like Apple Photos): kept on the phone and on Google Drive; the PC script writes date,
        // location and rotation into the original on its next run.
        h["photos.set_date"] = { args, ctx in
            let a = try ctx.decode(PhotoEditArgs.self, args)
            guard let date = a.date, PhotoEdit.isValidDate(date) else { throw ClaudeCommandError.badArgument("date must be YYYY-MM-DDTHH:MM:SS") }
            let editor = try await ClaudeCommandHandlers.editable(a.photoId, store, editor)
            return try await ClaudeCommandHandlers.editCall { try await editor.setDate(a.photoId, date) }
        }
        h["photos.set_location"] = { args, ctx in
            let a = try ctx.decode(PhotoEditArgs.self, args)
            guard let lat = a.lat, let lon = a.lon, PhotoEditLocation(lat: lat, lon: lon).isValid else {
                throw ClaudeCommandError.badArgument("lat must be -90…90 and lon -180…180")
            }
            let editor = try await ClaudeCommandHandlers.editable(a.photoId, store, editor)
            return try await ClaudeCommandHandlers.editCall { try await editor.setLocation(a.photoId, PhotoEditLocation(lat: lat, lon: lon)) }
        }
        h["photos.rotate"] = { args, ctx in
            let a = try ctx.decode(PhotoEditArgs.self, args)
            guard let d = a.degrees, [90, 180, 270, -90].contains(d) else { throw ClaudeCommandError.badArgument("degrees must be 90, 180 or 270") }
            let editor = try await ClaudeCommandHandlers.editable(a.photoId, store, editor)
            return try await ClaudeCommandHandlers.editCall { try await editor.rotate(a.photoId, by: d) }
        }
        h["photos.revert"] = { args, ctx in
            let a = try ctx.decode(PhotoEditArgs.self, args)
            let editor = try await ClaudeCommandHandlers.editable(a.photoId, store, editor)
            return try await ClaudeCommandHandlers.editCall { try await editor.revert(a.photoId) }
        }
        h["photos.favorite"] = { args, ctx in
            let a = try ctx.decode(PhotoIDsArgs.self, args)
            let (ids, note) = await ClaudeCommandHandlers.known(a.photoIds, store)
            try await store.update { $0.setFavorite(ids, a.favorite ?? true) }
            return note
        }
        h["photos.set_title"] = { args, ctx in
            let a = try ctx.decode(PhotoTitleArgs.self, args)
            guard a.title != nil || a.caption != nil else { return "nothing to change" }
            let (ids, _) = await ClaudeCommandHandlers.known([a.photoId], store)
            guard !ids.isEmpty else { throw ClaudeCommandError.missing("photo") }
            try await store.update { $0.setMeta(a.photoId, title: a.title, caption: a.caption) }
            return nil
        }
        h["photos.album_create"] = { args, ctx in
            let a = try ctx.decode(PhotoAlbumArgs.self, args)
            let (ids, note) = await ClaudeCommandHandlers.known(a.photoIds ?? [], store)
            let created = ISO8601DateFormatter().string(from: ctx.now)
            try await ClaudeCommandHandlers.albumCall(store) { try $0.createAlbum(id: a.albumId, name: a.name ?? "", photos: ids, createdAt: created) }
            return note
        }
        h["photos.album_rename"] = { args, ctx in
            let a = try ctx.decode(PhotoAlbumArgs.self, args)
            try await ClaudeCommandHandlers.albumCall(store) { try $0.renameAlbum(a.albumId, a.name ?? "") }
            return nil
        }
        h["photos.album_delete"] = { args, ctx in
            let a = try ctx.decode(PhotoAlbumArgs.self, args)
            try await ClaudeCommandHandlers.albumCall(store) { try $0.deleteAlbum(a.albumId) }
            return nil
        }
        h["photos.album_add"] = { args, ctx in
            let a = try ctx.decode(PhotoAlbumArgs.self, args)
            let (ids, note) = await ClaudeCommandHandlers.known(a.photoIds ?? [], store)
            try await ClaudeCommandHandlers.albumCall(store) { try $0.addToAlbum(a.albumId, ids) }
            return note
        }
        h["photos.album_remove"] = { args, ctx in
            let a = try ctx.decode(PhotoAlbumArgs.self, args)
            try await ClaudeCommandHandlers.albumCall(store) { try $0.removeFromAlbum(a.albumId, a.photoIds ?? []) }
            return nil
        }
        h["photos.album_cover"] = { args, ctx in
            let a = try ctx.decode(PhotoAlbumArgs.self, args)
            guard let p = a.photoId else { throw ClaudeCommandError.badArgument("missing \"photoId\"") }
            let (ids, _) = await ClaudeCommandHandlers.known([p], store)
            guard !ids.isEmpty else { throw ClaudeCommandError.missing("photo") }
            try await ClaudeCommandHandlers.albumCall(store) { try $0.setCover(a.albumId, p) }
            return nil
        }
        h["photos.person_name"] = { args, ctx in
            let a = try ctx.decode(PhotoPersonArgs.self, args)
            try await store.update { $0.setPersonName(a.cluster, a.name) }
            return nil
        }
        h["photos.send"] = { args, ctx in
            let a = try ctx.decode(PhotoSendArgs.self, args)
            if a.target == "saved" {
                let (ids, note) = await ClaudeCommandHandlers.known(a.photoIds, store)
                guard !ids.isEmpty else { throw ClaudeCommandError.missing("photo") }
                guard let saver else { throw ClaudeCommandError.failed("Saving photos to Saved is not available on this device") }
                let saved = try await saver.save(photoIDs: ids)
                return [note, saved].compactMap { $0 }.joined(separator: "; ").nilIfEmpty
            }
            guard let target = PhotoSendTarget(rawValue: a.target) else { throw ClaudeCommandError.badArgument("unknown target \(a.target)") }
            let (ids, note) = await ClaudeCommandHandlers.known(a.photoIds, store)
            guard !ids.isEmpty else { throw ClaudeCommandError.missing("photo") }
            guard let sender else { throw ClaudeCommandError.failed("Sending photos is not available on this device") }
            let sent = try await sender.send(PhotoSendRequest(photoIDs: ids, target: target, text: a.text?.commandText))
            return [note, sent].compactMap { $0 }.joined(separator: "; ").nilIfEmpty
        }
        // Claude's photos_delete, after Andrea confirmed: originals to the Google Drive trash, hidden in the app.
        // Applied when at least one photo went; the result names the ones that did not and why.
        // Andrea confirmed in the chat (confirm_action), so the phone does not ask again; it still takes at most 50 photos
        // and only photos the loaded manifest lists and that are not deleted already.
        h["photos.delete"] = { args, ctx in
            let a = try ctx.decode(PhotoIDsArgs.self, args)
            guard a.photoIds.count <= 50 else { throw ClaudeCommandError.failed("at most 50 photos per delete") }
            guard await store.knownIDs() != nil else {
                throw ClaudeCommandError.failed("Photos has not loaded the archive yet; open Library › Photos and try again")
            }
            let deleted = Set(await store.state().deleted)
            let (known, note) = await ClaudeCommandHandlers.known(a.photoIds, store)
            let ids = known.filter { !deleted.contains($0) }
            guard !ids.isEmpty else { throw ClaudeCommandError.missing("photo") }
            guard let deleter else { throw ClaudeCommandError.failed("Deleting photos is not available on this device") }
            let out = await deleter.delete(ids)
            guard !out.deleted.isEmpty else { throw ClaudeCommandError.failed(out.summary) }
            return [note, out.summary].compactMap { $0 }.joined(separator: "; ")
        }
        return h
    }
}
