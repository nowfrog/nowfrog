import Foundation

/// The Queue section's data on the phone: the last server copy (readable offline), the phone's queued changes applied
/// on top, staged media waiting to upload, and the activity log. Shared by the screens and the App Intents.
public actor SocialStore {
    struct Meta: Codable {
        var version: Int?
        /// First version only: client id → server id of posts created from the phone.
        var idMap: [String: Int] = [:]
        /// Activity already written ("queued:<id>", "published:<id>").
        var recorded: Set<String> = []
        /// Staged file → its URL on the server, so a retried change never uploads twice.
        var uploads: [String: SocialMedia] = [:]
        var lastPull: Date?
    }

    public static let service = ServiceID.bufferbuddy

    private let mirrors: MirrorStore
    private let metaStore: JSONFileStore
    public nonisolated let stagingDirectory: URL
    private let activityLog: ActivityLog
    private let now: @Sendable () -> Date

    private var base = SocialSnapshot.empty
    private var serverLog: [SocialLogEntry] = []
    private var pending: [(id: UUID, op: SocialOp)] = []
    private var meta = Meta()
    private var view = SocialSnapshot.empty
    private var broadcaster = Broadcaster<SocialSnapshot>()
    private var loaded = false

    public init(mirrors: MirrorStore, metaStore: JSONFileStore, stagingDirectory: URL, activityDirectory: URL,
                now: @escaping @Sendable () -> Date) {
        self.mirrors = mirrors
        self.metaStore = metaStore
        self.stagingDirectory = stagingDirectory
        self.activityLog = ActivityLog(directory: activityDirectory)
        self.now = now
    }

    // MARK: Reading

    /// Reads the offline copy (once).
    public func load() async {
        guard !loaded else { return }
        loaded = true
        let states = await mirrors.load([SocialState].self, service: Self.service, collection: "state")
        let drafts = await mirrors.load([SocialDraft].self, service: Self.service, collection: "drafts")
        serverLog = await mirrors.load([SocialLogEntry].self, service: Self.service, collection: "log")
        base = SocialSnapshot(state: states.first ?? .empty, drafts: drafts)
        meta = (try? metaStore.read(Meta.self, name: "social-meta")) ?? Meta()
        recompute()
    }

    public func snapshot() -> SocialSnapshot { view }
    public func log() -> [SocialLogEntry] { serverLog }
    public var apiVersion: Int? { meta.version }
    public var lastPull: Date? { meta.lastPull }
    public var pendingCount: Int { pending.count }

    public func changes() -> AsyncStream<SocialSnapshot> { broadcaster.subscribe(initial: view) }

    public func draft(_ ref: String) -> SocialDraft? {
        if let d = view.drafts.first(where: { $0.matches(ref) }) { return d }
        if ref.hasPrefix("c-"), let id = meta.idMap[String(ref.dropFirst(2))] { return view.drafts.first { $0.serverId == id } }
        return nil
    }

    public func searchItems() -> [SearchItem] { SocialSearch.items(view, now: now()) }

    /// The section's own activity (Documents/Social/activity.jsonl), newest first.
    public func activity(limit: Int = 200) -> [ActivityEvent] {
        let events = (try? activityLog.read().events) ?? []
        return Array(events.sorted { $0.at > $1.at }.prefix(limit))
    }

    // MARK: Changes from the phone

    public static func encode(_ op: SocialOp) throws -> Data { try JSONFileStore.makeEncoder().encode(op) }
    public static func decode(_ change: PendingChange) throws -> SocialOp {
        try JSONFileStore.makeDecoder().decode(SocialOp.self, from: change.payload)
    }

    /// Applies a change on the phone at once and returns it for the sync queue. Call `forget` if queuing fails.
    public func record(_ op: SocialOp) throws -> PendingChange {
        let change = PendingChange(service: Self.service, kind: op.kind, payload: try Self.encode(op), createdAt: now())
        pending.append((change.id, op))
        recompute()
        if case .create(let input) = op {
            let title = SocialDraft(text: input.text, createdAt: now()).title
            try? activityLog.append(ActivityEvent(section: .social, kind: .created, itemId: "c-\(input.clientId)", title: title,
                                                  at: now(), value: nil))
        }
        return change
    }

    public func forget(_ id: UUID) {
        pending.removeAll { $0.id == id }
        recompute()
    }

    /// The queue's current content for this service (after a sync, or at launch).
    public func setPending(_ changes: [PendingChange]) {
        pending = changes.filter { $0.service == Self.service }.compactMap { c in (try? Self.decode(c)).map { (c.id, $0) } }
        recompute()
    }

    // MARK: Server copy

    public func setVersion(_ v: Int) {
        guard meta.version != v else { return }
        meta.version = v
        saveMeta()
    }

    /// Replaces the server copy, writes new activity events, and returns them.
    @discardableResult
    public func applyServer(state: SocialState, drafts: [SocialDraft], log: [SocialLogEntry]) async throws -> [ActivityEvent] {
        base = SocialSnapshot(state: state, drafts: drafts)
        serverLog = log
        try await mirrors.save([state], service: Self.service, collection: "state")
        try await mirrors.save(drafts, service: Self.service, collection: "drafts")
        try await mirrors.save(log, service: Self.service, collection: "log")
        // Posts created on the first version are now known by their server id.
        let plan = SocialActivityPlanner.plan(drafts: drafts, recorded: meta.recorded, now: now())
        if !plan.events.isEmpty {
            try activityLog.append(plan.events)
            meta.recorded.formUnion(plan.keys)
        }
        meta.lastPull = now()
        saveMeta()
        recompute()
        return plan.events
    }

    /// Applies a server answer for one post at once (send now), until the next pull.
    public func patchServerDraft(_ d: SocialDraft) {
        if let i = base.drafts.firstIndex(where: { $0.serverId == d.serverId }) { base.drafts[i] = d } else { base.drafts.append(d) }
        recompute()
    }

    public func mapClientId(_ clientId: String, to serverId: Int) {
        meta.idMap[clientId] = serverId
        saveMeta()
    }

    /// The server's address of a post: its id, or `c-<uuid>` mapped to an id on the first version.
    public func resolve(_ ref: String) -> String? {
        if !ref.hasPrefix("c-") { return ref }
        if let id = meta.idMap[String(ref.dropFirst(2))] { return String(id) }
        return base.drafts.first { $0.matches(ref) }?.serverId.map(String.init)
    }

    public func idMap() -> [String: Int] { meta.idMap }

    // MARK: Staged media

    public func stagedURL(_ m: SocialLocalMedia) -> URL { stagingDirectory.appendingPathComponent(m.fileName) }

    /// Copies a picked file into the staging folder (the original may vanish, e.g. a Shortcuts temp file).
    public func stage(file: URL, type: SocialMediaKind, mimeType: String) throws -> SocialLocalMedia {
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let ext = file.pathExtension.isEmpty ? Self.ext(for: mimeType) : file.pathExtension.lowercased()
        let name = "\(UUID().uuidString.lowercased()).\(ext)"
        try FileManager.default.copyItem(at: file, to: stagingDirectory.appendingPathComponent(name))
        return SocialLocalMedia(fileName: name, type: type, mimeType: mimeType)
    }

    public func stage(data: Data, type: SocialMediaKind, mimeType: String) throws -> SocialLocalMedia {
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString.lowercased()).\(Self.ext(for: mimeType))"
        try data.write(to: stagingDirectory.appendingPathComponent(name), options: .atomic)
        return SocialLocalMedia(fileName: name, type: type, mimeType: mimeType)
    }

    public func uploaded(_ fileName: String) -> SocialMedia? { meta.uploads[fileName] }

    public func setUploaded(_ fileName: String, _ media: SocialMedia) {
        meta.uploads[fileName] = media
        saveMeta()
    }

    /// Deletes staged files and upload records no queued change needs any more.
    public func cleanupStaging() {
        let needed = Set(pending.flatMap { $0.op.localMedia.map(\.fileName) })
        let fm = FileManager.default
        if let names = try? fm.contentsOfDirectory(atPath: stagingDirectory.path) {
            for name in names where !needed.contains(name) {
                try? fm.removeItem(at: stagingDirectory.appendingPathComponent(name))
            }
        }
        let before = meta.uploads.count
        meta.uploads = meta.uploads.filter { needed.contains($0.key) }
        if meta.uploads.count != before { saveMeta() }
    }

    public static func ext(for mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        default: return "bin"
        }
    }

    /// MIME type and kind for a file extension the server accepts; nil for anything else (HEIC must be converted first).
    public static func mediaType(forExtension ext: String) -> (mime: String, kind: SocialMediaKind)? {
        switch ext.lowercased() {
        case "jpg", "jpeg": return ("image/jpeg", .image)
        case "png": return ("image/png", .image)
        case "gif": return ("image/gif", .image)
        case "webp": return ("image/webp", .image)
        case "mp4", "m4v": return ("video/mp4", .video)
        case "mov": return ("video/quicktime", .video)
        case "webm": return ("video/webm", .video)
        default: return nil
        }
    }

    // MARK: Private

    private func recompute() {
        view = SocialReplay.apply(pending.map(\.op), to: base, idMap: meta.idMap, now: now())
        broadcaster.send(view)
    }

    private func saveMeta() {
        try? metaStore.write(meta, name: "social-meta")
    }
}

/// Sends one staged file to BufferBuddy. The app streams it from disk (URLSession upload from file).
public protocol SocialUploader: Sendable {
    func upload(file: URL, mimeType: String, fileName: String, client: APIClient, version: Int) async throws -> SocialMedia
}

/// The sync engine's bridge to BufferBuddy: uploads staged media, sends queued changes, refreshes the offline copy.
public struct SocialAdapter: ServiceAdapter {
    public let service = ServiceID.bufferbuddy
    let store: SocialStore
    let api: @Sendable () async -> SocialAPI?
    let uploader: any SocialUploader
    let pendingChanges: @Sendable () async -> [PendingChange]
    let onPulled: @Sendable ([ActivityEvent]) async -> Void

    public init(store: SocialStore, uploader: any SocialUploader, api: @escaping @Sendable () async -> SocialAPI?,
                pendingChanges: @escaping @Sendable () async -> [PendingChange],
                onPulled: @escaping @Sendable ([ActivityEvent]) async -> Void = { _ in }) {
        self.store = store
        self.uploader = uploader
        self.api = api
        self.pendingChanges = pendingChanges
        self.onPulled = onPulled
    }

    func client() async throws -> SocialAPI {
        guard let api = await api() else { throw APIError.unauthorized }
        return api
    }

    func version(_ api: SocialAPI) async throws -> Int {
        if let v = await store.apiVersion { return v }
        let v = try await api.version()
        await store.setVersion(v)
        return v
    }

    /// The change's media with every staged file uploaded (each file once, even across retries).
    func media(for op: SocialOp, api: SocialAPI, version: Int) async throws -> [SocialMedia]? {
        let items: [SocialMediaItem]
        switch op {
        case .create(let input): items = input.media
        case .update(_, let patch):
            guard let m = patch.media else { return nil }
            items = m
        default: return nil
        }
        var out: [SocialMedia] = []
        for item in items {
            switch item {
            case .remote(let m):
                out.append(m)
            case .local(let m):
                if let done = await store.uploaded(m.fileName) {
                    out.append(SocialMedia(url: done.url, type: done.type, altText: m.altText))
                    continue
                }
                let url = await store.stagedURL(m)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw APIError.rejected(status: 400, message: "A media file of this post is missing on the phone")
                }
                var sent = try await uploader.upload(file: url, mimeType: m.mimeType, fileName: m.fileName, client: api.client, version: version)
                sent.altText = m.altText
                await store.setUploaded(m.fileName, sent)
                out.append(sent)
            }
        }
        return out
    }

    public func push(_ change: PendingChange) async throws {
        let api = try await client()
        let version = try await version(api)
        let op = try SocialStore.decode(change)
        let media = try await media(for: op, api: api, version: version)
        // Snapshots for the first version's routes, which need ids and full posts.
        let idMap = await store.idMap()
        let drafts = await store.snapshot().drafts
        let baseIds = Dictionary(drafts.compactMap { d in d.clientId.flatMap { c in d.serverId.map { (c, $0) } } }, uniquingKeysWith: { a, _ in a })
        let resolve: (String) -> String? = { ref in
            guard ref.hasPrefix("c-") else { return ref }
            let c = String(ref.dropFirst(2))
            return (idMap[c] ?? baseIds[c]).map(String.init)
        }
        let current: (String) -> SocialDraft? = { ref in
            drafts.first { $0.matches(ref) } ?? resolve(ref).flatMap { id in drafts.first { $0.serverId.map(String.init) == id } }
        }
        let created = try await api.push(op, version: version, media: media, resolve: resolve, current: current)
        if case .create(let input) = op, let created { await store.mapClientId(input.clientId, to: created) }
    }

    /// Buffer channels that need attention: a warning next to a green status, never a failed sync.
    public func warning() async -> String? {
        await store.snapshot().state.channelWarning
    }

    public func pull() async throws {
        let api = try await client()
        let version = try await api.version()
        await store.setVersion(version)
        let state = try await api.state(version: version)
        let drafts = try await api.drafts(version: version)
        let log = (try? await api.activity(version: version, limit: 200)) ?? []
        let events = try await store.applyServer(state: state, drafts: drafts, log: log)
        await store.setPending(await pendingChanges())
        await store.cleanupStaging()
        await onPulled(events)
    }
}
