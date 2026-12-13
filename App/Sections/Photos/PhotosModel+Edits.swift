import SwiftUI
import CoreLocation
import ImageIO
import UniformTypeIdentifiers
import NowfrogCore

// Edits, like Apple Photos and non-destructive: the original on Google Drive is never changed by the app. A recipe per
// photo lives in Documents/Photos/edits (backed up) and in `.nowfrog/edits` on Drive (plus a full-size render when the
// pixels change), written by `PhotoEditSync` once Drive allows it. The grid, viewer, Info, search and sorting show the
// edit at once; the PC script writes date, location and rotation into the original on its next run.

extension Notification.Name {
    /// An edit changed (`object`: the photo ids): grids redraw their visible cells.
    static let photoEditsChanged = Notification.Name("nowfrog.photoEditsChanged")
}

/// Drive's edits folder through the connected client, looked up at each call (Drive may connect later).
struct LiveEditDrive: PhotoEditDrive {
    let originals: PhotoOriginals

    func uploadEdit(name: String, data: Data, mimeType: String) async throws {
        let client = try await originals.trashClient()
        try await client.uploadEdit(name: name, data: data, mimeType: mimeType)
    }

    func trashEdit(name: String) async throws {
        let client = try await originals.trashClient()
        try await client.trashEdit(name: name)
    }
}

extension PhotosModel {
    // MARK: Looking up

    /// The photo as the manifest publishes it (no edit overlaid, deleted ones included).
    func rawEntry(_ id: String) -> PhotoEntry? {
        guard let published, let i = publishedIndex[id], published.photos.indices.contains(i) else { return nil }
        return published.photos[i]
    }

    /// The photo as the app shows it (the edit's date, place and size overlaid), fresh even while a viewer keeps the
    /// grids from rebuilding.
    func shownEntry(_ entry: PhotoEntry) -> PhotoEntry {
        guard let raw = rawEntry(entry.id) else { return entry }
        return edits[entry.id]?.overlay(raw) ?? raw
    }

    /// Has edits Revert can take back (a pending restore is not one).
    func isEdited(_ id: String) -> Bool {
        guard let e = edits[id] else { return false }
        return !e.isRestore && !e.isEmpty
    }

    /// The clockwise turn the app adds to the original as it is on Drive now.
    func pendingTurn(_ id: String) -> Int {
        edits[id]?.pendingTurn(rawEntry(id)?.edit) ?? 0
    }

    /// The rotation the original on Drive already carries (the editor's starting point).
    func baseRotation(_ id: String) -> Int {
        edits[id]?.baseRotation(applied: rawEntry(id)?.edit?.metaVersion ?? 0) ?? 0
    }

    /// Metadata edits and Revert (Info, the viewer's menu, Claude's commands).
    var editor: PhotoEditor {
        PhotoEditor(store: editStore,
                    entry: { [weak self] id in await self?.rawEntry(id) },
                    placeName: { loc in await PhotoPlaceNames.name(loc) },
                    changed: { [weak self] ids in await self?.editsChanged(ids) })
    }

    // MARK: Changing

    /// Saves the editor's result (pixels and rotation).
    func saveLook(_ id: String, recipe: PhotoEditRecipe, rotate: Int) async {
        guard let raw = rawEntry(id) else { return }
        var e = edits[id] ?? PhotoEdit.new(for: raw)
        e.path = raw.path
        e.setLook(recipe, rotate: rotate)
        await save(e)
    }

    /// Saves a video's play range (nil = the whole video).
    func saveTrim(_ id: String, _ trim: PhotoVideoTrim?) async {
        guard let raw = rawEntry(id) else { return }
        var e = edits[id] ?? PhotoEdit.new(for: raw)
        e.path = raw.path
        e.setTrim(trim)
        await save(e)
    }

    private func save(_ e: PhotoEdit) async {
        do {
            try await editStore.save(e)
            await editsChanged([e.id])
        } catch {
            toast = error.localizedDescription
        }
    }

    /// Adjust Date & Time: `date` read as local wall-clock time.
    func setDate(_ id: String, _ date: Date) async {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        do {
            _ = try await editor.setDate(id, f.string(from: date))
        } catch {
            toast = error.localizedDescription
        }
    }

    func setLocation(_ id: String, _ location: PhotoEditLocation) async {
        do {
            _ = try await editor.setLocation(id, location)
        } catch {
            toast = error.localizedDescription
        }
    }

    func rotate(_ id: String, by degrees: Int) async {
        do {
            _ = try await editor.rotate(id, by: degrees)
        } catch {
            toast = error.localizedDescription
        }
    }

    /// Revert to Original.
    func revertEdit(_ id: String) async {
        do {
            _ = try await editor.revert(id)
            toast = "Reverted to Original"
        } catch {
            toast = error.localizedDescription
        }
    }

    /// Photos deleted: their edits go too (local recipe, and both files on Drive).
    func editsDeleted(_ ids: [String]) async {
        let gone = ids.filter { edits[$0] != nil || rawEntry($0)?.edit != nil }
        guard !gone.isEmpty else { return }
        for id in gone { try? await editStore.remove(id) }
        edits = await editStore.all()
        updateEditLooks()
        syncEdits()
    }

    /// After any edit change: the screens show it (grids now; the order and search once no viewer is open), and the
    /// upload starts.
    func editsChanged(_ ids: [String]) async {
        edits = await editStore.all()
        updateEditLooks()
        for id in ids { PhotoViewerImages.forget(id) }
        NotificationCenter.default.post(name: .photoEditsChanged, object: ids)
        if viewersOpen > 0 { reapplyWhenViewerCloses = true } else { await reapply() }
        syncEdits()
    }

    // MARK: Drive

    /// Writes waiting edits to Drive (only when connected with permission to write; else says why they wait).
    func syncEdits() {
        Task {
            let waiting = await editStore.queue().items.count
            editsWaiting = waiting
            guard waiting > 0, let editSync else {
                editSyncProblem = nil
                return
            }
            guard originals.config != nil else {
                editSyncProblem = "Google Drive is not set up in this build: edits stay on this iPhone."
                return
            }
            guard originals.connected else {
                editSyncProblem = "Connect Google Drive to save edits there."
                return
            }
            guard originals.canDelete else {
                editSyncProblem = "Reconnect Google Drive to save edits there."
                return
            }
            let out = await editSync.run()
            editsWaiting = await editStore.queue().items.count
            if let b = out.blockingError { originals.deleteRefused(b) }
            if let b = out.blocking {
                editSyncProblem = b == "offline" ? "Offline: edits will be saved to Google Drive later." : b
            } else if let f = out.failed.values.first {
                editSyncProblem = "Some edits could not be saved to Google Drive: \(f)"
            } else {
                editSyncProblem = nil
            }
        }
    }

    /// The full-size render uploaded next to the edit (from the original, off the main thread).
    func renderForUpload(_ e: PhotoEdit) async throws -> Data {
        guard let raw = rawEntry(e.id) else { throw GoogleDriveError.notFound(e.path) }
        let url = try await originals.localURL(for: raw)
        let turn = e.pendingTurn(raw.edit)
        return try await Task.detached(priority: .utility) {
            try PhotoEditRenderer.jpeg(originalURL: url, edit: e, turn: turn)
        }.value
    }

    // MARK: Images

    /// The viewer's image: the original with its edit (rendered off the main thread), or the plain original.
    func viewerImage(for p: PhotoEntry, maxPixel: CGFloat, priority: TaskPriority = .userInitiated) async throws -> UIImage? {
        let turn = pendingTurn(p.id)
        guard let e = edits[p.id], !p.isVideo, e.render != nil || turn != 0 else {
            return try await originals.image(for: p, maxPixel: maxPixel, priority: priority)
        }
        let url = try await originals.localURL(for: p)
        let recipe = e.render != nil ? e.recipe : PhotoEditRecipe()
        return await Task.detached(priority: priority) {
            PhotoEditRenderer.preview(url: url, recipe: recipe, turn: turn, maxPixel: maxPixel)?.preparingForDisplay()
        }.value
    }

    /// The original decoded as it is on Drive (the editor's source).
    func editSource(for p: PhotoEntry) async throws -> UIImage? {
        try await originals.image(for: p, maxPixel: 2400)
    }

    /// Where edited thumbnails are kept (Caches: never backed up, never uploaded).
    static var editedThumbnails: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nowfrog-photos/edited", isDirectory: true)
    }

    /// Tells the thumbnails and the viewer which photos look different, and renders edited thumbnails that are missing.
    func updateEditLooks() {
        var looks: [String: PhotoThumbnails.Look] = [:]
        var missing: [(PhotoEdit, PhotoEntry, URL, Int)] = []
        for (id, e) in edits {
            guard let raw = rawEntry(id) else { continue }
            let turn = e.pendingTurn(raw.edit)
            // The pack thumbnail is the PC's render of an older edit: the thumbnail is made from the original instead.
            let fromOriginal = e.render != nil || raw.edit?.render != nil
            guard fromOriginal || turn != 0 else { continue }
            var key = (try? e.recipe.withLogCleared.encodedData()) ?? Data()
            key.append(Data("|\(e.render != nil)|\(turn)|\(raw.edit?.metaVersion ?? 0)|\(raw.edit?.render ?? "")|\(raw.pack ?? "")\(raw.off)".utf8))
            let stamp = String(SHA256.hex(key).prefix(16))
            var file: URL?
            if fromOriginal {
                let f = Self.editedThumbnails.appendingPathComponent("\(id)-\(stamp).jpg")
                file = f
                if !FileManager.default.fileExists(atPath: f.path) { missing.append((e, raw, f, turn)) }
            }
            looks[id] = PhotoThumbnails.Look(stamp: stamp, turn: fromOriginal ? 0 : turn, rendered: file)
        }
        thumbs.setLooks(looks)
        PhotoViewerImages.stamps = looks.mapValues(\.stamp)
        guard !missing.isEmpty else { return }
        Task { await renderThumbnails(missing) }
    }

    /// Edited thumbnails (512 px), one at a time: from the pack thumbnail when it is the original's, else from the
    /// original (already on the phone, or downloaded when Drive is connected).
    private func renderThumbnails(_ list: [(PhotoEdit, PhotoEntry, URL, Int)]) async {
        var done: [String] = []
        for (e, raw, file, turn) in list {
            var source: UIImage?
            if raw.edit?.render == nil, let d = await thumbs.data(for: raw) {
                source = await Task.detached(priority: .utility) { downsample(d, maxPixel: 1024) }.value
            }
            if source == nil {
                var url = await originals.cachedURL(raw)
                if url == nil, originals.connected { url = try? await originals.localURL(for: raw) }
                if let url { source = await Task.detached(priority: .utility) { downsample(url: url, maxPixel: 1024) }.value }
            }
            guard let source else { continue }
            let recipe = e.recipe
            let ok = await Task.detached(priority: .utility) { () -> Bool in
                guard let cg = source.cgImage, let out = PhotoEditRenderer.render(recipe, turn: turn, image: cg, maxPixel: 512) else {
                    return false
                }
                return PhotoEditImageFiles.writeJPEG(out, to: file, quality: 0.9)
            }.value
            if ok { done.append(e.id) }
        }
        if !done.isEmpty {
            thumbs.forget(done)
            NotificationCenter.default.post(name: .photoEditsChanged, object: done)
        }
    }

    /// After a manifest: restores the script applied are cleaned up, and originals the script changed since the last
    /// manifest (re-dated, rotated) are dropped from the phone's cache so the new file is downloaded.
    func editsApplied(_ raw: PhotoManifest) {
        let url = editsAppliedURL
        let now = Dictionary(raw.photos.compactMap { p in p.edit.map { (p.id, $0.metaVersion) } }, uniquingKeysWith: { a, _ in a })
        let cache = originals.cache, parts = originals.videoParts
        Task.detached(priority: .utility) {
            let before = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: url))) ?? [:]
            guard before != now else { return }
            for (id, v) in now where before[id] != v {
                cache.remove(id)
                for ext in ["mov", "mp4", "m4v", "3gp", "MOV", "MP4"] {
                    cache.remove(id + "." + ext)
                    VideoPartialFile.discard(directory: parts, key: id + "." + ext)
                }
            }
            if let d = try? JSONEncoder().encode(now) { try? d.write(to: url, options: .atomic) }
        }
        let changedIDs = now.keys.filter { id in edits[id] != nil }
        for id in changedIDs { PhotoViewerImages.forget(id) }
        let photos = raw.photos
        let editor = self.editor
        Task {
            await editor.finishRestores(photos)
            updateEditLooks()
        }
    }
}

extension PhotoEditRecipe {
    /// The recipe without its bookkeeping (what the pixels depend on).
    var withLogCleared: PhotoEditRecipe {
        var r = self
        r.rotations = []
        r.place = nil
        return r
    }

    func encodedData() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }
}

/// Writing small JPEGs (edited thumbnails) to Caches.
enum PhotoEditImageFiles {
    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

/// Place names for an edited location ("Taormina, IT", like the PC's), looked up on the phone.
enum PhotoPlaceNames {
    static func name(_ loc: PhotoEditLocation) async -> String? {
        let geocoder = CLGeocoder()
        guard let mark = try? await geocoder.reverseGeocodeLocation(CLLocation(latitude: loc.lat, longitude: loc.lon)).first else {
            return nil
        }
        let town = mark.locality ?? mark.subAdministrativeArea ?? mark.administrativeArea ?? mark.name
        guard let town else { return mark.isoCountryCode }
        return mark.isoCountryCode.map { "\(town), \($0)" } ?? town
    }
}

/// Claude's `photos.set_date` / `set_location` / `rotate` / `revert`: the same editor as Info and the viewer.
@MainActor
final class PhotoCommandEditor: PhotoEditing {
    weak var model: PhotosModel?

    private func editor() async throws -> PhotoEditor {
        guard let model else { throw ClaudeCommandError.failed("Photos is not ready") }
        if model.published == nil { await model.refresh() }
        return model.editor
    }

    nonisolated func setDate(_ id: String, _ date: String) async throws -> String? {
        try await editor().setDate(id, date)
    }

    nonisolated func setLocation(_ id: String, _ location: PhotoEditLocation) async throws -> String? {
        try await editor().setLocation(id, location)
    }

    nonisolated func rotate(_ id: String, by degrees: Int) async throws -> String? {
        try await editor().rotate(id, by: degrees)
    }

    nonisolated func revert(_ id: String) async throws -> String? {
        try await editor().revert(id)
    }
}
