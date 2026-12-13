import Foundation

/// What is still to be done on Drive, photo by photo (the newest request for a photo replaces older ones).
public struct PhotoEditQueue: Codable, Sendable, Equatable {
    public enum Op: String, Codable, Sendable {
        /// Write `<id>.json` (and `<id>.jpg` when the edit has a render, else trash an old one).
        case upload
        /// Trash `<id>.json` and `<id>.jpg`.
        case remove
    }

    public struct Item: Codable, Sendable, Equatable {
        public var id: String
        public var op: Op
        /// Distinguishes a request from a newer one for the same photo made while it ran.
        public var seq: Int
        public var attempts: Int
        public var error: String?

        public init(id: String, op: Op, seq: Int, attempts: Int = 0, error: String? = nil) {
            self.id = id
            self.op = op
            self.seq = seq
            self.attempts = attempts
            self.error = error
        }
    }

    public var items: [Item]
    public var nextSeq: Int

    public init(items: [Item] = [], nextSeq: Int = 1) {
        self.items = items
        self.nextSeq = nextSeq
    }

    @discardableResult
    public mutating func enqueue(_ id: String, _ op: Op) -> Item {
        items.removeAll { $0.id == id }
        let item = Item(id: id, op: op, seq: nextSeq)
        nextSeq += 1
        items.append(item)
        return item
    }

    /// Done: dropped, unless a newer request for the photo came in meanwhile.
    public mutating func finish(_ item: Item) {
        items.removeAll { $0.id == item.id && $0.seq == item.seq }
    }

    /// Failed: kept (tried again on the next run), the reason recorded.
    public mutating func fail(_ item: Item, _ error: String) {
        guard let i = items.firstIndex(where: { $0.id == item.id && $0.seq == item.seq }) else { return }
        items[i].attempts += 1
        items[i].error = error
    }

    public func pending(_ id: String) -> Op? { items.last { $0.id == id }?.op }
}

/// The phone's edits (`Documents/Photos/edits/<id>.json`, the shared format, in the backup) and what is still to be
/// written to Drive (`Documents/Photos/edits-queue.json`). Renders never live here: they are made from the original
/// when uploading (Documents goes to the backup, and photos never go to the nowfrog server).
public actor PhotoEditStore {
    public nonisolated let directory: URL
    private var cache: [String: PhotoEdit]?
    private var queueCache: PhotoEditQueue?

    /// `directory` is `Documents/Photos`.
    public init(directory: URL) {
        self.directory = directory
    }

    public nonisolated var editsDirectory: URL { directory.appendingPathComponent("edits", isDirectory: true) }
    public nonisolated var queueURL: URL { directory.appendingPathComponent("edits-queue.json") }

    private func fileURL(_ id: String) -> URL { editsDirectory.appendingPathComponent(id + ".json") }

    /// Every edit, by photo id (files that do not decode, or whose name is not their id, are skipped).
    public func all() -> [String: PhotoEdit] {
        if let cache { return cache }
        var out: [String: PhotoEdit] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: editsDirectory, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f), let e = try? PhotoEdit.decode(d),
                  PhotoEdit.isSafeID(e.id), f.deletingPathExtension().lastPathComponent == e.id else { continue }
            out[e.id] = e
        }
        cache = out
        return out
    }

    public func edit(_ id: String) -> PhotoEdit? { all()[id] }

    /// Drops the in-memory copies (the backup restored the files).
    public func reload() {
        cache = nil
        queueCache = nil
    }

    /// Saves an edit (stamped `updated` = `now`) and queues its upload. An empty edit is removed instead.
    @discardableResult
    public func save(_ edit: PhotoEdit, now: Date = Date()) throws -> PhotoEdit {
        guard PhotoEdit.isSafeID(edit.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        if edit.isEmpty {
            try remove(edit.id)
            return edit
        }
        var e = edit
        e.updated = Self.stamp(now)
        e.recipe.restore = false
        try write(e)
        try updateQueue { $0.enqueue(e.id, .upload) }
        return e
    }

    /// Keeps an edit on the phone only (Revert's restore marker): nothing is queued for Drive.
    public func saveLocal(_ edit: PhotoEdit) throws {
        guard PhotoEdit.isSafeID(edit.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(edit)
    }

    private func write(_ e: PhotoEdit) throws {
        try FileManager.default.createDirectory(at: editsDirectory, withIntermediateDirectories: true)
        try e.encoded().write(to: fileURL(e.id), options: .atomic)
        var all = self.all()
        all[e.id] = e
        cache = all
    }

    /// Forgets the local edit without touching Drive (a restore marker the script caught up with).
    public func forget(_ id: String) {
        guard PhotoEdit.isSafeID(id) else { return }
        try? FileManager.default.removeItem(at: fileURL(id))
        var all = self.all()
        all[id] = nil
        cache = all
    }

    /// Forgets the local edit and queues trashing its files on Drive (Revert before the script ran, a deleted photo, a
    /// restore the script applied).
    public func remove(_ id: String) throws {
        guard PhotoEdit.isSafeID(id) else { return }
        try? FileManager.default.removeItem(at: fileURL(id))
        var all = self.all()
        all[id] = nil
        cache = all
        try updateQueue { $0.enqueue(id, .remove) }
    }

    public func queue() -> PhotoEditQueue {
        if let queueCache { return queueCache }
        let q = (try? Data(contentsOf: queueURL)).flatMap { try? JSONDecoder().decode(PhotoEditQueue.self, from: $0) } ?? PhotoEditQueue()
        queueCache = q
        return q
    }

    public func updateQueue(_ body: (inout PhotoEditQueue) -> Void) throws {
        var q = queue()
        body(&q)
        guard q != queueCache else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(q).write(to: queueURL, options: .atomic)
        queueCache = q
    }

    public static func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }
}

/// What one sync run did.
public struct PhotoEditSyncResult: Sendable, Equatable {
    public var done: [String] = []
    public var failed: [String: String] = [:]
    /// The error that stopped the run (Drive not connected, no permission to write, offline).
    public var blocking: String?
    public var blockingError: GoogleDriveError?

    public init() {}
}

/// Writes queued edits to Drive, oldest request first, each once per run: the render (made from the original by the
/// app) before the JSON, so the script never sees a JSON whose render is missing. Not connected, no write scope, or
/// offline stops the run (everything stays queued); another failure skips that photo until the next run.
public actor PhotoEditSync {
    let store: PhotoEditStore
    let drive: any PhotoEditDrive
    let render: @Sendable (PhotoEdit) async throws -> Data
    private var running: Task<PhotoEditSyncResult, Never>?
    private var again = false

    public init(store: PhotoEditStore, drive: any PhotoEditDrive, render: @escaping @Sendable (PhotoEdit) async throws -> Data) {
        self.store = store
        self.drive = drive
        self.render = render
    }

    /// Runs (a call while running asks for one more pass and joins it).
    @discardableResult
    public func run() async -> PhotoEditSyncResult {
        if let running {
            again = true
            return await running.value
        }
        let task = Task { await self.loop() }
        running = task
        let out = await task.value
        running = nil
        return out
    }

    private func loop() async -> PhotoEditSyncResult {
        var out = PhotoEditSyncResult()
        repeat {
            again = false
            out = await pass()
        } while again && out.blocking == nil
        return out
    }

    static func blocks(_ e: Error) -> Bool {
        if let a = e as? APIError, a == .offline { return true }
        guard let g = e as? GoogleDriveError else { return false }
        switch g {
        case .notConfigured, .notConnected, .needsReconnect, .auth, .libraryNotFound: return true
        case .notFound, .http, .notInArchive, .ambiguous: return false
        }
    }

    private static func reason(_ e: Error) -> String {
        if let a = e as? APIError, a == .offline { return "offline" }
        return (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
    }

    private func pass() async -> PhotoEditSyncResult {
        var out = PhotoEditSyncResult()
        for item in await store.queue().items {
            do {
                try await process(item)
                try? await store.updateQueue { $0.finish(item) }
                out.done.append(item.id)
            } catch {
                let why = Self.reason(error)
                try? await store.updateQueue { $0.fail(item, why) }
                if Self.blocks(error) {
                    out.blocking = why
                    out.blockingError = error as? GoogleDriveError
                    return out
                }
                out.failed[item.id] = why
            }
        }
        return out
    }

    private func process(_ item: PhotoEditQueue.Item) async throws {
        switch item.op {
        case .remove:
            try await drive.trashEdit(name: item.id + ".json")
            try await drive.trashEdit(name: item.id + ".jpg")
        case .upload:
            guard let e = await store.edit(item.id) else { return }
            if e.render != nil {
                let jpg = try await render(e)
                try await drive.uploadEdit(name: e.renderName, data: jpg, mimeType: "image/jpeg")
            } else {
                try await drive.trashEdit(name: e.renderName)
            }
            try await drive.uploadEdit(name: e.jsonName, data: e.encoded(), mimeType: "application/json")
        }
    }
}
