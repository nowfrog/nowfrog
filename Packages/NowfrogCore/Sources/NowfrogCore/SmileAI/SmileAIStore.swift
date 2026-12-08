import Foundation

public enum SmileAIStoreError: Error, Equatable, LocalizedError {
    case notFound
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "That item no longer exists."
        case .invalid(let why): return why
        }
    }
}

/// Activity kinds of SmileAI besides the shared `created` (upload), `edited` (tag), `deleted`, `watched`.
public enum SmileAIActivity {
    public static let favorited = ActivityKind(rawValue: "favorited")
}

public struct SmileInboxResult: Equatable, Sendable {
    public var staged: Int
    public var refused: [String]
}

/// Files handed over by the Shortcuts action, waiting for the store to pick them up
/// (`<inbox>/<folder>/<uuid>/<name>`): the action may run while the app's store is not loaded.
public enum SmileInbox {
    public static func drop(_ data: Data, filename: String, folder: SmileFolder, inbox: URL) throws {
        let dir = inbox.appendingPathComponent(folder.rawValue, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = SmileNames.sanitize(filename)
        if name.isEmpty { name = "upload" }
        try data.write(to: dir.appendingPathComponent(name), options: .atomic)
    }
}

/// The device's copy of the SmileAI cloud: gallery, Shorts, favourites and storage, mirrored for offline use.
/// Every change is made here first, queued for the server (SyncQueue) and logged in `SmileAI/activity.jsonl`.
public actor SmileAIStore {
    public struct Snapshot: Equatable, Sendable {
        public var media: [SmileMedia]
        public var favorites: Set<String>
        public var storage: SmileStorage?
        public var lastPullAt: Date?
    }

    struct Meta: Codable, Equatable, Sendable {
        var favorites: [String] = []
        /// Local favourites have been merged into the server's set once (the route exists only on the patched server).
        var favoritesUploaded = false
        var promptsSupported = false
        var storage: SmileStorage?
        var lastPullAt: Date?
        var activitySent = 0
        var activityRouteMissingAt: Date?
    }

    /// Every queued change names its item by key; uploads add the type.
    struct Payload: Codable, Equatable {
        var key: String
        var on: Bool?
        var mime: String?
    }

    public static let service = ServiceID.smileai

    private let mirrors: MirrorStore
    private let queue: SyncQueue
    public nonisolated let log: ActivityLog
    /// Uploads waiting to go (`<files>/<folder>/<name>`).
    public nonisolated let filesDirectory: URL
    /// Downloaded and uploaded originals (`<cache>/<folder>/<name>`), a cache the system may empty.
    public nonisolated let cacheDirectory: URL
    public nonisolated let inboxDirectory: URL
    private let maxUploadBytes: Int64
    private let now: @Sendable () -> Date

    private var media: [SmileMedia] = []
    private var index: [String: Int] = [:]
    private var meta = Meta()
    private var loaded = false
    private var broadcaster = Broadcaster<Snapshot>()

    public init(mirrors: MirrorStore, queue: SyncQueue, activityDirectory: URL, filesDirectory: URL, cacheDirectory: URL,
                inboxDirectory: URL, maxUploadBytes: Int64 = SmileNames.maxUploadBytes, now: @escaping @Sendable () -> Date) {
        self.mirrors = mirrors
        self.queue = queue
        self.log = ActivityLog(directory: activityDirectory)
        self.filesDirectory = filesDirectory
        self.cacheDirectory = cacheDirectory
        self.inboxDirectory = inboxDirectory
        self.maxUploadBytes = maxUploadBytes
        self.now = now
    }

    // MARK: Reading

    public func load() async {
        guard !loaded else { return }
        loaded = true
        media = await mirrors.load([SmileMedia].self, service: Self.service, collection: "media")
        meta = await mirrors.load([Meta].self, service: Self.service, collection: "meta").first ?? Meta()
        sortAndIndex()
    }

    public func snapshot() -> Snapshot {
        Snapshot(media: media, favorites: Set(meta.favorites), storage: meta.storage, lastPullAt: meta.lastPullAt)
    }

    public func loadedSnapshot() async -> Snapshot {
        await load()
        return snapshot()
    }

    public func changes() async -> AsyncStream<Snapshot> {
        await load()
        return broadcaster.subscribe(initial: snapshot())
    }

    public func media(_ key: String) -> SmileMedia? { index[key].map { media[$0] } }

    public var promptsSupported: Bool { meta.promptsSupported }

    public func searchItems() -> [SearchItem] {
        media.map { m in
            let subtitle = [m.kindLabel, m.tag, m.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return SearchItem(id: "smileai:\(m.key)", section: .smileai, title: m.name, subtitle: subtitle, body: m.prompt ?? "", date: m.date)
        }
    }

    // MARK: Files

    public nonisolated static func file(_ root: URL, _ key: String) -> URL? {
        guard let (folder, name) = SmileMedia.split(key), !name.contains("/"), name != "..", name != "." else { return nil }
        return root.appendingPathComponent(folder.rawValue, isDirectory: true).appendingPathComponent(name)
    }

    /// Where the app keeps a downloaded original of `key`.
    public nonisolated func cacheFile(_ key: String) -> URL? { Self.file(cacheDirectory, key) }

    /// The staged upload or the cached original, if this iPhone has one.
    public nonisolated func localFile(_ key: String) -> URL? {
        let fm = FileManager.default
        for root in [filesDirectory, cacheDirectory] {
            if let url = Self.file(root, key), fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private func removeLocalFiles(_ key: String) {
        for root in [filesDirectory, cacheDirectory] {
            if let url = Self.file(root, key) { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: Changes

    /// Tag, model and prompt of a gallery item (the web's categorise sheet). Empty values clear.
    public func categorize(_ key: String, tag: String?, model: String?, prompt: String?) async throws {
        await load()
        guard let i = index[key] else { throw SmileAIStoreError.notFound }
        guard media[i].folder == .ai else { throw SmileAIStoreError.invalid("Shorts have no tags") }
        func clean(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        let old = media[i]
        var m = old
        m.tag = clean(tag)
        m.model = clean(model)
        m.prompt = clean(prompt)
        m.categorized = true
        guard m != old else { return }
        media[i] = m
        let pending = await queue.pending(for: Self.service)
        if let last = pending.last, last.kind == "ai.categorize", decode(last)?.key == key {
            // The queued change reads the item when it is sent: it covers this edit too.
        } else {
            try await enqueue("ai.categorize", Payload(key: key))
        }
        try await persist()
        append(.edited, m)
        broadcast()
    }

    public func delete(_ key: String) async throws {
        await load()
        guard let i = index[key] else { throw SmileAIStoreError.notFound }
        let m = media.remove(at: i)
        sortAndIndex()
        meta.favorites.removeAll { $0 == key }
        // Changes about this item that have not gone yet are pointless now.
        for c in await queue.pending(for: Self.service) where decode(c)?.key == key {
            await queue.remove(c.id)
        }
        if m.pendingUpload {
            for f in await queue.failed() where f.change.service == Self.service && decode(f.change)?.key == key {
                await queue.discardFailed(f.change.id)
            }
        } else {
            try await enqueue(m.folder == .ai ? "ai.delete" : "short.delete", Payload(key: key))
        }
        removeLocalFiles(key)
        try await persist()
        append(.deleted, m)
        broadcast()
    }

    public func setFavorite(_ key: String, _ on: Bool) async throws {
        await load()
        guard let m = media(key) else { throw SmileAIStoreError.notFound }
        let has = meta.favorites.contains(key)
        guard has != on else { return }
        if on { meta.favorites.append(key) } else { meta.favorites.removeAll { $0 == key } }
        meta.favorites.sort()
        if !m.pendingUpload { try await enqueue("favorite.set", Payload(key: key, on: on)) }
        try await persist()
        if on { append(SmileAIActivity.favorited, m) }
        broadcast()
    }

    /// Copies (or moves) a file into the upload queue under a server-safe, unique name.
    @discardableResult
    public func stageUpload(file: URL, originalName: String, folder: SmileFolder, move: Bool = false) async throws -> SmileMedia {
        await load()
        let name = try uploadName(originalName, folder: folder)
        guard let target = Self.file(filesDirectory, SmileMedia.key(folder, name)) else { throw SmileAIStoreError.invalid("Bad name") }
        let fm = FileManager.default
        let incoming = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        try checkSize(incoming, name)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        if move { try fm.moveItem(at: file, to: target) } else { try fm.copyItem(at: file, to: target) }
        let size = (try? fm.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0
        return try await addStaged(name: name, folder: folder, size: size)
    }

    @discardableResult
    public func stageUpload(data: Data, originalName: String, folder: SmileFolder) async throws -> SmileMedia {
        await load()
        let name = try uploadName(originalName, folder: folder)
        guard let target = Self.file(filesDirectory, SmileMedia.key(folder, name)) else { throw SmileAIStoreError.invalid("Bad name") }
        try checkSize(Int64(data.count), name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
        return try await addStaged(name: name, folder: folder, size: Int64(data.count))
    }

    /// Cloudflare refuses request bodies over 100 MB before the function runs.
    func checkSize(_ size: Int64, _ name: String) throws {
        guard size <= maxUploadBytes else {
            throw SmileAIStoreError.invalid("\(name) is larger than 100 MB, the most the server accepts")
        }
    }

    func uploadName(_ original: String, folder: SmileFolder) throws -> String {
        var name = SmileNames.sanitize(original)
        if name.isEmpty || name.hasPrefix(".") { name = "upload_\(Int64(now().timeIntervalSince1970 * 1000))" }
        guard SmileNames.accepts(name, folder: folder) else {
            throw SmileAIStoreError.invalid(folder == .tiky ? "Shorts only take videos (\(name))" : "Not a supported photo or video (\(name))")
        }
        let taken = Set(media.filter { $0.folder == folder }.map(\.name))
        return SmileNames.unique(name, taken: taken)
    }

    private func addStaged(name: String, folder: SmileFolder, size: Int64) async throws -> SmileMedia {
        let m = SmileMedia(name: name, folder: folder, kind: SmileNames.kind(name) ?? .video, date: now(), size: size, etag: "",
                           categorized: folder == .tiky, pendingUpload: true)
        media.append(m)
        sortAndIndex()
        do {
            try await enqueue("upload", Payload(key: m.key, mime: SmileNames.mime(name)))
        } catch {
            media.removeAll { $0.key == m.key }
            sortAndIndex()
            removeLocalFiles(m.key)
            throw error
        }
        try await persist()
        append(.created, m)
        broadcast()
        return m
    }

    /// Picks up what the Shortcuts action left in the inbox.
    @discardableResult
    public func ingestInbox() async -> SmileInboxResult {
        await load()
        var result = SmileInboxResult(staged: 0, refused: [])
        let fm = FileManager.default
        for folder in SmileFolder.allCases {
            let root = inboxDirectory.appendingPathComponent(folder.rawValue, isDirectory: true)
            guard let drops = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for drop in drops.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let files = (try? fm.contentsOfDirectory(at: drop, includingPropertiesForKeys: nil)) ?? []
                for file in files {
                    do {
                        try await stageUpload(file: file, originalName: file.lastPathComponent, folder: folder, move: true)
                        result.staged += 1
                    } catch {
                        result.refused.append(file.lastPathComponent)
                    }
                }
                try? fm.removeItem(at: drop)
            }
        }
        return result
    }

    // MARK: Sync support

    /// The server has the file: the staged copy becomes the cached original.
    public func uploadSucceeded(_ key: String, _ result: SmileUploadResult) async {
        guard let i = index[key] else { return }
        var m = media[i]
        let staged = Self.file(filesDirectory, key)
        if !result.name.isEmpty { m.name = result.name }
        m.pendingUpload = false
        if result.size > 0 { m.size = result.size }
        media[i] = m
        sortAndIndex()
        if let staged, let target = Self.file(cacheDirectory, m.key) {
            let fm = FileManager.default
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            if (try? fm.moveItem(at: staged, to: target)) == nil { try? fm.removeItem(at: staged) }
        }
        if let k = meta.favorites.firstIndex(of: key) {
            // Favourited while it waited: the server hears about it now.
            meta.favorites[k] = m.key
            meta.favorites.sort()
            try? await enqueue("favorite.set", Payload(key: m.key, on: true))
        }
        try? await persist()
        broadcast()
    }

    /// The name was taken on the server (409): give the staged upload the next free name.
    public func renamePending(_ key: String) async throws -> SmileMedia? {
        await load()
        guard let i = index[key], media[i].pendingUpload else { return nil }
        var m = media[i]
        let taken = Set(media.filter { $0.folder == m.folder }.map(\.name))
        let name = SmileNames.unique(m.name, taken: taken)
        guard let from = Self.file(filesDirectory, key), let to = Self.file(filesDirectory, SmileMedia.key(m.folder, name)) else { return nil }
        try FileManager.default.moveItem(at: from, to: to)
        m.name = name
        media[i] = m
        sortAndIndex()
        try await persist()
        broadcast()
        return m
    }

    /// Applies a pull. Items with queued edits or deletes keep their local state; staged uploads stay while their
    /// upload is queued (or set aside, so it can be retried). Prompts stay local when the server cannot store them.
    public func merge(_ state: SmileServerState) async throws {
        await load()
        var edits = Set<String>(), deletes = Set<String>(), uploads = Set<String>()
        var favs: [String: Bool] = [:]
        for c in await queue.pending(for: Self.service) {
            guard let p = decode(c) else { continue }
            switch c.kind {
            case "ai.categorize": edits.insert(p.key)
            case "ai.delete", "short.delete": deletes.insert(p.key)
            case "upload": uploads.insert(p.key)
            case "favorite.set": favs[p.key] = p.on ?? false
            default: break
            }
        }
        for f in await queue.failed() where f.change.service == Self.service && f.change.kind == "upload" {
            if let p = decode(f.change) { uploads.insert(p.key) }
        }

        let old = Dictionary(media.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [SmileMedia] = []
        var seen = Set<String>()
        for var m in state.gallery + state.shorts where !deletes.contains(m.key) && seen.insert(m.key).inserted {
            if let o = old[m.key] {
                if edits.contains(m.key) {
                    m.tag = o.tag
                    m.model = o.model
                    m.prompt = o.prompt
                    m.categorized = o.categorized
                } else if !state.promptsSupported {
                    m.prompt = o.prompt
                }
            }
            next.append(m)
        }
        for o in media where o.pendingUpload && uploads.contains(o.key) && !seen.contains(o.key) {
            next.append(o)
        }
        media = next
        sortAndIndex()

        var favorites = Set(meta.favorites)
        if let server = state.favorites {
            if !meta.favoritesUploaded {
                for k in favorites.subtracting(server).sorted() where favs[k] == nil && index[k] != nil {
                    try await enqueue("favorite.set", Payload(key: k, on: true))
                }
                favorites.formUnion(server)
                meta.favoritesUploaded = true
            } else {
                favorites = server
            }
            for (k, on) in favs {
                if on { favorites.insert(k) } else { favorites.remove(k) }
            }
        }
        meta.favorites = favorites.filter { index[$0] != nil }.sorted()
        meta.promptsSupported = state.promptsSupported
        if let s = state.storage { meta.storage = s }
        meta.lastPullAt = now()
        try await persist()
        broadcast()
    }

    /// A favourite could not be sent (no route on the live server): it stays here and goes up once the route exists.
    public func noteFavoritesRouteMissing() async {
        meta.favoritesUploaded = false
        try? await saveMeta()
    }

    // MARK: Activity

    /// A Short (or gallery video) watched for `seconds`.
    public func recordWatched(_ key: String, seconds: Int) {
        guard let m = media(key), m.isVideo, seconds > 0 else { return }
        append(.watched, m, value: Decimal(seconds))
    }

    public func allActivity() -> [ActivityEvent] {
        ((try? log.read().events) ?? []).filter { $0.section == .smileai }
    }

    func unsentActivity() -> (events: [ActivityEvent], total: Int) {
        let all = (try? log.read().events) ?? []
        let from = min(meta.activitySent, all.count)
        return (Array(all[from...]), all.count)
    }

    func markActivitySent(upTo total: Int) async {
        meta.activitySent = total
        meta.activityRouteMissingAt = nil
        try? await saveMeta()
    }

    func activityRouteMissing() -> Bool {
        guard let at = meta.activityRouteMissingAt else { return false }
        return now().timeIntervalSince(at) < 24 * 3600
    }

    func noteActivityRouteMissing() async {
        meta.activityRouteMissingAt = now()
        try? await saveMeta()
    }

    private func append(_ kind: ActivityKind, _ m: SmileMedia, value: Decimal? = nil) {
        try? log.append(ActivityEvent(section: .smileai, kind: kind, itemId: m.key, title: m.name, at: now(), value: value))
    }

    // MARK: Internals

    func decode(_ change: PendingChange) -> Payload? {
        try? JSONDecoder().decode(Payload.self, from: change.payload)
    }

    private func enqueue(_ kind: String, _ payload: Payload) async throws {
        let data = try JSONEncoder().encode(payload)
        try await queue.enqueue(PendingChange(service: Self.service, kind: kind, payload: data, createdAt: now()))
    }

    private func persist() async throws {
        try await mirrors.save(media, service: Self.service, collection: "media")
        try await saveMeta()
    }

    private func saveMeta() async throws {
        try await mirrors.save([meta], service: Self.service, collection: "meta")
    }

    private func sortAndIndex() {
        media.sort(by: SmileQuery.newestFirst)
        index = [:]
        for (i, m) in media.enumerated() { index[m.key] = i }
    }

    private func broadcast() { broadcaster.send(snapshot()) }

    /// Forget the server copy (logout or another server).
    public func reset() async {
        await load()
        media = []
        index = [:]
        meta = Meta()
        try? await persist()
        broadcast()
    }
}
