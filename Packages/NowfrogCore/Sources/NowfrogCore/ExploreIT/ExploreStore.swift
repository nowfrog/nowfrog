import Foundation

/// Activity kinds of the ExploreIT section (besides the shared `created`, `edited`, `deleted`).
public enum ExploreActivity {
    public static let liked = ActivityKind(rawValue: "liked")
    public static let unliked = ActivityKind(rawValue: "unliked")
}

public enum ExploreStoreError: Error, Equatable, LocalizedError {
    case notFound
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "That photo no longer exists."
        case .invalid(let why): return why
        }
    }
}

/// The phone's copy of the ExploreIT library: every photo and the two Profile settings, mirrored (MirrorStore) so
/// the section reads offline. Every change lands here first, is queued for the Worker (SyncQueue) and logged in
/// `ExploreIT/activity.jsonl`. New photos wait as files until their upload goes through, one queue entry each, so a
/// bulk upload resumes photo by photo after a crash, a lost connection or a restart.
public actor ExploreStore {
    public struct Snapshot: Equatable, Sendable {
        public var photos: [ExplorePhoto]
        public var rowTexts: [Int: String]
        public var order: [String]
    }

    struct Meta: Codable, Equatable, Sendable {
        /// SHA-256 of each upload still waiting, by local id: the same file added twice is skipped.
        var hashes: [String: String] = [:]
        var settings: [String: ExploreSettingValue] = [:]
    }

    public enum AddResult: Equatable, Sendable {
        case added(ExplorePhoto)
        case duplicate
    }

    public static let service = ServiceID.exploreit
    static let uploadsFolder = "uploads"
    static let originalsFolder = "original"

    private let mirrors: MirrorStore
    private let queue: SyncQueue
    public nonisolated let log: ActivityLog
    /// Uploads waiting (`<files>/uploads/<filename>`).
    public nonisolated let filesDirectory: URL
    /// Originals this phone already has (`<cache>/original/<filename>`): uploaded from here or downloaded.
    public nonisolated let cacheDirectory: URL?
    private let now: @Sendable () -> Date

    private var photos: [ExplorePhoto] = []
    private var index: [String: Int] = [:]
    private var meta = Meta()
    private var loaded = false
    private var broadcaster = Broadcaster<Snapshot>()

    public init(mirrors: MirrorStore, queue: SyncQueue, activityDirectory: URL, filesDirectory: URL,
                cacheDirectory: URL? = nil, now: @escaping @Sendable () -> Date) {
        self.mirrors = mirrors
        self.queue = queue
        self.log = ActivityLog(directory: activityDirectory)
        self.filesDirectory = filesDirectory
        self.cacheDirectory = cacheDirectory
        self.now = now
    }

    // MARK: Reading

    public func load() async {
        guard !loaded else { return }
        loaded = true
        photos = await mirrors.load([ExplorePhoto].self, service: Self.service, collection: "photos")
        meta = await mirrors.load([Meta].self, service: Self.service, collection: "meta").first ?? Meta()
        reindex()
        broadcaster.send(snapshot())
    }

    public func snapshot() -> Snapshot {
        Snapshot(photos: photos, rowTexts: ExploreProfile.decodeTexts(meta.settings[ExploreSettingKey.rowTexts]?.value),
                 order: ExploreProfile.decodeOrder(meta.settings[ExploreSettingKey.order]?.value))
    }

    public func changes() async -> AsyncStream<Snapshot> {
        await load()
        return broadcaster.subscribe(initial: snapshot())
    }

    public func photo(_ id: String) -> ExplorePhoto? { index[id].map { photos[$0] } }

    public func settingForPush(_ key: String) -> ExploreSettingValue? { meta.settings[key] }

    public func searchItems() -> [SearchItem] {
        var items: [SearchItem] = []
        for p in photos {
            let tags = p.tags
            guard !tags.isEmpty else { continue }
            items.append(SearchItem(id: "exploreit:\(p.id)", section: .exploreit, title: tags.map { "#\($0)" }.joined(separator: " "),
                                    subtitle: p.liked ? "Liked photo" : "Photo", date: p.date))
        }
        for t in ExploreTags.summaries(photos) {
            items.append(SearchItem(id: "exploreit:tag:\(t.name)", section: .exploreit, title: "#\(t.name)",
                                    subtitle: t.count == 1 ? "1 post" : "\(t.count) posts"))
        }
        return items
    }

    /// The waiting upload's file.
    public func uploadFile(_ id: String) -> URL? {
        guard let p = photo(id), p.pendingUpload, let url = uploadURL(p.filename) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The original on this phone (waiting upload or cached copy), if any.
    public func localOriginal(_ filename: String) -> URL? {
        Self.localOriginal(filename, files: filesDirectory, cache: cacheDirectory)
    }

    public nonisolated static func localOriginal(_ filename: String, files: URL, cache: URL?) -> URL? {
        let fm = FileManager.default
        if let staged = ExploreFilename.path(in: files.appendingPathComponent(uploadsFolder, isDirectory: true), filename),
           fm.fileExists(atPath: staged.path) { return staged }
        if let cache, let cached = ExploreFilename.path(in: cache.appendingPathComponent(originalsFolder, isDirectory: true), filename),
           fm.fileExists(atPath: cached.path) { return cached }
        return nil
    }

    // MARK: Uploads

    var nowMs: Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded()) }

    /// Adds a photo (JPEG/PNG/WebP; the caller converts HEIC) and queues its upload.
    @discardableResult
    public func addPhoto(data: Data, ext: String, hashtags: String, rating: Int) async throws -> AddResult {
        await load()
        guard !data.isEmpty else { throw ExploreStoreError.invalid("The photo is empty.") }
        let hash = SHA256.hex(data)
        if meta.hashes.values.contains(hash) { return .duplicate }
        let id = UUID().uuidString.lowercased()
        let filename = "\(id).\(ExploreInbox.cleanExt(ext))"
        let dir = filesDirectory.appendingPathComponent(Self.uploadsFolder, isDirectory: true)
        guard let target = ExploreFilename.path(in: dir, filename) else { throw ExploreStoreError.invalid("Bad file name") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
        let t = nowMs
        let photo = ExplorePhoto(id: id, filename: filename, hashtags: ExploreTags.normalize(hashtags),
                                 rating: max(0, min(5, rating)), timestamp: t, createdAt: t, pendingUpload: true)
        photos.insert(photo, at: 0)
        reindex()
        meta.hashes[id] = hash
        do {
            try await enqueue("photo.upload", IdPayload(id: id))
        } catch {
            photos.removeFirst()
            reindex()
            meta.hashes[id] = nil
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        try await persist()
        append([event(.created, photo)])
        broadcaster.send(snapshot())
        return .added(photo)
    }

    /// Takes the photos the Shortcuts action left in the inbox. Returns how many became uploads.
    @discardableResult
    public func importInbox(_ inbox: ExploreInbox) async throws -> Int {
        var added = 0
        for entry in inbox.entries() {
            guard let data = try? Data(contentsOf: entry.file) else { continue }
            if case .added = try await addPhoto(data: data, ext: entry.meta.ext, hashtags: entry.meta.hashtags, rating: entry.meta.rating) {
                added += 1
            }
            inbox.remove(entry)
        }
        return added
    }

    /// The server took the upload: the photo gets its server id and name, the file moves to the originals cache,
    /// and a change made while it was on its way is queued now.
    public func applyUploaded(localId: String, server: ExplorePhoto, sentHashtags: String, sentRating: Int) async {
        meta.hashes[localId] = nil
        guard let i = index[localId] else {
            // Deleted on this phone while it was being uploaded.
            try? await enqueue("photo.delete", IdPayload(id: server.id))
            try? await persist()
            return
        }
        let local = photos[i]
        var p = server
        p.pendingUpload = false
        if p.createdAt == nil { p.createdAt = local.createdAt }
        let changed = local.hashtags != sentHashtags || local.rating != sentRating
        if changed {
            p.hashtags = local.hashtags
            p.rating = local.rating
            p.timestamp = nextTs(after: server.timestamp)
        }
        photos[i] = p
        reindex()
        if let staged = uploadURL(local.filename) { moveToCache(staged: staged, as: p.filename) }
        if changed { try? await enqueue("photo.put", IdPayload(id: p.id)) }
        try? await persist()
        broadcaster.send(snapshot())
    }

    /// Keeps a downloaded original (Save / Share) so it is not fetched twice.
    public func cacheOriginal(_ file: URL, filename: String) {
        moveToCache(staged: file, as: filename)
    }

    // MARK: Edits

    public func setLiked(_ id: String, _ liked: Bool) async throws {
        try await mutate(id) { p in
            if liked {
                guard p.rating != 5 else { return false }
                p.rating = 5
            } else {
                guard p.rating == 5 else { return false }
                p.rating = 0
            }
            return true
        } events: { _, new in [self.event(liked ? ExploreActivity.liked : ExploreActivity.unliked, new)] }
    }

    public func setRating(_ id: String, _ rating: Int) async throws {
        let r = max(0, min(5, rating))
        try await mutate(id) { p in
            guard p.rating != r else { return false }
            p.rating = r
            return true
        } events: { old, new in
            if new.liked != old.liked { return [self.event(new.liked ? ExploreActivity.liked : ExploreActivity.unliked, new)] }
            return [self.event(.edited, new)]
        }
    }

    public func setHashtags(_ id: String, _ input: String) async throws {
        let normalized = ExploreTags.normalize(input)
        try await mutate(id) { p in
            guard p.hashtags != normalized else { return false }
            p.hashtags = normalized
            return true
        } events: { _, new in [self.event(.edited, new)] }
    }

    public func delete(_ id: String) async throws {
        await load()
        guard let i = index[id] else { throw ExploreStoreError.notFound }
        let before = likedIds()
        let p = photos.remove(at: i)
        reindex()
        if p.pendingUpload {
            for change in await queue.pending(for: Self.service) where change.kind == "photo.upload" {
                if let payload = try? JSONDecoder().decode(IdPayload.self, from: change.payload), payload.id == id {
                    await queue.remove(change.id)
                }
            }
            meta.hashes[id] = nil
            if let staged = uploadURL(p.filename) { try? FileManager.default.removeItem(at: staged) }
        } else {
            try await enqueue("photo.delete", IdPayload(id: id))
            removeCached(p.filename)
        }
        try await keepCaptions(before: before)
        try await persist()
        append([event(.deleted, p)])
        broadcaster.send(snapshot())
    }

    /// The server no longer has the photo (deleted elsewhere): deletion wins, it goes here too.
    public func removeMissing(_ id: String) async {
        guard let i = index[id] else { return }
        let p = photos.remove(at: i)
        reindex()
        removeCached(p.filename)
        try? await persist()
        broadcaster.send(snapshot())
    }

    /// Profile › Save: both settings with the same fresh timestamp, like the web.
    public func saveProfile(order: [String], rowTexts: [Int: String]) async throws {
        await load()
        let t = nextTs(after: max(meta.settings[ExploreSettingKey.rowTexts]?.timestamp ?? 0,
                                  meta.settings[ExploreSettingKey.order]?.timestamp ?? 0))
        meta.settings[ExploreSettingKey.rowTexts] = ExploreSettingValue(value: ExploreProfile.encodeTexts(rowTexts), timestamp: t)
        meta.settings[ExploreSettingKey.order] = ExploreSettingValue(value: ExploreProfile.encodeOrder(order), timestamp: t)
        try await enqueueSetting(ExploreSettingKey.rowTexts)
        try await enqueueSetting(ExploreSettingKey.order)
        try await persist()
        broadcaster.send(snapshot())
    }

    // MARK: Sync

    /// Applies the server's library and settings. Photos with queued changes keep the phone's copy, queued deletes
    /// stay deleted, uploads still waiting stay; anything else the server no longer has was deleted elsewhere.
    public func merge(photos server: [ExplorePhoto], settings: [String: ExploreSettingValue]) async throws {
        await load()
        var putIds = Set<String>(), deleteIds = Set<String>(), settingKeys = Set<String>()
        for c in await queue.pending(for: Self.service) {
            switch c.kind {
            case "photo.put":
                if let p = try? JSONDecoder().decode(IdPayload.self, from: c.payload) { putIds.insert(p.id) }
            case "photo.delete":
                if let p = try? JSONDecoder().decode(IdPayload.self, from: c.payload) { deleteIds.insert(p.id) }
            case "setting.put":
                if let p = try? JSONDecoder().decode(SettingPayload.self, from: c.payload) { settingKeys.insert(p.key) }
            default: break
            }
        }
        let local = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [ExplorePhoto] = []
        var seen = Set<String>()
        for s in server where ExploreFilename.isSafe(s.filename) && seen.insert(s.id).inserted {
            if deleteIds.contains(s.id) { continue }
            if putIds.contains(s.id), let l = local[s.id] { out.append(l); continue }
            var n = s
            n.pendingUpload = false
            if n.createdAt == nil { n.createdAt = local[s.id]?.createdAt }
            out.append(n)
        }
        for l in photos where l.pendingUpload && !seen.contains(l.id) { out.append(l) }
        let kept = Set(out.map(\.filename))
        for l in photos where !kept.contains(l.filename) && !l.pendingUpload { removeCached(l.filename) }
        photos = out.sorted { $0.timestamp != $1.timestamp ? $0.timestamp > $1.timestamp : $0.id < $1.id }
        reindex()
        for (key, remote) in settings where !settingKeys.contains(key) {
            if let current = meta.settings[key], current.timestamp > remote.timestamp { continue }
            meta.settings[key] = remote
        }
        try await persist()
        broadcaster.send(snapshot())
    }

    // MARK: Activity

    public func allActivity() -> [ActivityEvent] {
        ((try? log.read().events) ?? []).filter { $0.section == .exploreit }
    }

    func event(_ kind: ActivityKind, _ p: ExplorePhoto) -> ActivityEvent {
        let tags = p.tags
        let title = tags.isEmpty ? "Photo" : tags.map { "#\($0)" }.joined(separator: " ")
        return ActivityEvent(section: .exploreit, kind: kind, itemId: p.id, title: title, at: now(), value: nil)
    }

    func append(_ events: [ActivityEvent]) {
        try? log.append(events)
    }

    // MARK: Internals

    struct IdPayload: Codable { let id: String }
    struct SettingPayload: Codable { let key: String }

    /// Liked photo ids as the Profile shows them.
    private func likedIds() -> [String] {
        let apiOrder = photos.sorted { $0.timestamp != $1.timestamp ? $0.timestamp > $1.timestamp : $0.id < $1.id }
        return ExploreProfile.liked(apiOrder, order: snapshot().order).map(\.id)
    }

    /// After the liked list changed, captions move with their photos (bug B14) and the new keys are queued.
    private func keepCaptions(before: [String]) async throws {
        let after = likedIds()
        guard before != after, let current = meta.settings[ExploreSettingKey.rowTexts] else { return }
        let texts = ExploreProfile.decodeTexts(current.value)
        let moved = ExploreProfile.rekey(texts, old: before, new: after)
        guard moved != texts else { return }
        meta.settings[ExploreSettingKey.rowTexts] = ExploreSettingValue(value: ExploreProfile.encodeTexts(moved),
                                                                        timestamp: nextTs(after: current.timestamp))
        try await enqueueSetting(ExploreSettingKey.rowTexts)
    }

    private func mutate(_ id: String, _ change: (inout ExplorePhoto) -> Bool,
                        events: (ExplorePhoto, ExplorePhoto) -> [ActivityEvent]) async throws {
        await load()
        guard let i = index[id] else { throw ExploreStoreError.notFound }
        let before = likedIds()
        let old = photos[i]
        var p = old
        guard change(&p) else { return }
        p.timestamp = nextTs(after: old.timestamp)
        photos[i] = p
        // A waiting upload sends whatever the photo holds when it goes: no separate put.
        if !p.pendingUpload { try await enqueuePut(id) }
        try await keepCaptions(before: before)
        try await persist()
        append(events(old, p))
        broadcaster.send(snapshot())
    }

    /// A new edit is always later than the stored one (sync is last write wins on `timestamp`).
    func nextTs(after old: Int64?) -> Int64 {
        let t = nowMs
        guard let old, old >= t else { return t }
        return old + 1
    }

    private func enqueuePut(_ id: String) async throws {
        // The put reads the photo when it is sent, so one already last in the queue covers this change too.
        if let last = await queue.pending(for: Self.service).last, last.kind == "photo.put",
           let p = try? JSONDecoder().decode(IdPayload.self, from: last.payload), p.id == id { return }
        try await enqueue("photo.put", IdPayload(id: id))
    }

    private func enqueueSetting(_ key: String) async throws {
        // Also read when sent: one waiting put per key is enough.
        for c in await queue.pending(for: Self.service) where c.kind == "setting.put" {
            if let p = try? JSONDecoder().decode(SettingPayload.self, from: c.payload), p.key == key { return }
        }
        try await enqueue("setting.put", SettingPayload(key: key))
    }

    private func enqueue<P: Encodable>(_ kind: String, _ payload: P) async throws {
        let data = try JSONEncoder().encode(payload)
        try await queue.enqueue(PendingChange(service: Self.service, kind: kind, payload: data, createdAt: now()))
    }

    /// Every path below comes from `ExploreFilename.path`: an unsafe name gives nil and nothing is touched.
    private func uploadURL(_ filename: String) -> URL? {
        ExploreFilename.path(in: filesDirectory.appendingPathComponent(Self.uploadsFolder, isDirectory: true), filename)
    }

    private func originalURL(_ filename: String) -> URL? {
        guard let cacheDirectory else { return nil }
        return ExploreFilename.path(in: cacheDirectory.appendingPathComponent(Self.originalsFolder, isDirectory: true), filename)
    }

    /// `staged` is one of our own files (an upload, or a download URLSession just made).
    private func moveToCache(staged: URL, as filename: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: staged.path) else { return }
        if let target = originalURL(filename) {
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            if (try? fm.moveItem(at: staged, to: target)) != nil { return }
        }
        try? fm.removeItem(at: staged)
    }

    private func removeCached(_ filename: String) {
        guard let target = originalURL(filename) else { return }
        try? FileManager.default.removeItem(at: target)
    }

    private func persist() async throws {
        try await mirrors.save(photos, service: Self.service, collection: "photos")
        try await mirrors.save([meta], service: Self.service, collection: "meta")
    }

    private func reindex() {
        index = [:]
        for (i, p) in photos.enumerated() { index[p.id] = i }
    }
}
