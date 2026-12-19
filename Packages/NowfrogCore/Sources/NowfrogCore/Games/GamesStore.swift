import Foundation

public enum GamesStoreError: Error, Equatable, LocalizedError {
    case notFound
    case sessionNotFound
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "That game no longer exists."
        case .sessionNotFound: return "That session no longer exists."
        case .invalid(let why): return why
        }
    }
}

/// Activity kinds of the Games section (besides the shared `created`, `completed`, `played`, `edited`, `deleted`).
public enum GameActivity {
    public static let started = ActivityKind(rawValue: "started")
    public static let shelved = ActivityKind(rawValue: "shelved")
    public static let rated = ActivityKind(rawValue: "rated")
}

/// The device's copy of the HalfFrog library (dossier §5 "level 2"): the screens read it, every change is written
/// here first, queued for the server (SyncQueue) and logged in `Games/activity.jsonl`. Works fully offline.
public actor GamesStore {
    public struct Snapshot: Equatable, Sendable {
        public var games: [GameRecord]
        public var tags: [GameTag]
        public var screenshots: [GameScreenshot]
        /// Moves every time a play session is logged, changed or removed (none of which touches a game): the screens
        /// reading the activity log follow it.
        public var activityRevision = 0
    }

    struct Meta: Codable, Equatable, Sendable {
        var cursor: Int64 = 0
        var needsFullPull = false
        /// How many events of the (append-only) activity log the server has received.
        var activitySent = 0
        var activityRouteMissingAt: Date?
    }

    public enum AddResult: Equatable, Sendable {
        case added(filename: String)
        /// Same content, same name: already there (the web's "Screenshot already exists").
        case duplicate
    }

    public enum FileKind: String, Sendable, CaseIterable {
        case covers, screenshots, thumbs, saves
    }

    public static let service = ServiceID.halffrog

    private let mirrors: MirrorStore
    private let queue: SyncQueue
    public nonisolated let log: ActivityLog
    /// Files waiting for upload, by kind (`<files>/<kind>/<name>`).
    public nonisolated let filesDirectory: URL
    /// Where uploaded files go once the server has them (a cache the app's image loader reads), nil = delete.
    public nonisolated let cacheDirectory: URL?
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var games: [GameRecord] = []
    private var index: [String: Int] = [:]
    private var tags: [GameTag] = []
    private var screenshots: [GameScreenshot] = []
    private var meta = Meta()
    private var loaded = false
    private var activityRevision = 0
    private var broadcaster = Broadcaster<Snapshot>()

    public init(mirrors: MirrorStore, queue: SyncQueue, activityDirectory: URL, filesDirectory: URL,
                cacheDirectory: URL? = nil, now: @escaping @Sendable () -> Date, calendar: Calendar) {
        self.mirrors = mirrors
        self.queue = queue
        self.log = ActivityLog(directory: activityDirectory)
        self.filesDirectory = filesDirectory
        self.cacheDirectory = cacheDirectory
        self.now = now
        self.calendar = calendar
    }

    // MARK: Loading and reading

    public func load() async {
        guard !loaded else { return }
        loaded = true
        games = await mirrors.load([GameRecord].self, service: Self.service, collection: "games")
        tags = await mirrors.load([GameTag].self, service: Self.service, collection: "tags")
        screenshots = await mirrors.load([GameScreenshot].self, service: Self.service, collection: "screenshots")
        meta = await mirrors.load([Meta].self, service: Self.service, collection: "meta").first ?? Meta()
        reindex()
        broadcaster.send(snapshot())
    }

    public func snapshot() -> Snapshot {
        Snapshot(games: games, tags: tags, screenshots: screenshots, activityRevision: activityRevision)
    }

    public func changes() async -> AsyncStream<Snapshot> {
        await load()
        return broadcaster.subscribe(initial: snapshot())
    }

    public func game(_ id: String) -> GameRecord? { index[id].map { games[$0] } }

    public var cursor: Int64 { meta.cursor }
    public var needsFullPull: Bool { meta.needsFullPull }

    public func searchItems() -> [SearchItem] { GameSearch.items(games, tags: tags) }

    /// The staged or cached copy of a file, if this device has one.
    public func localFile(_ kind: FileKind, _ name: String) -> URL? {
        Self.localFile(kind, name, files: filesDirectory, cache: cacheDirectory)
    }

    public nonisolated static func localFile(_ kind: FileKind, _ name: String, files: URL, cache: URL?) -> URL? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let fm = FileManager.default
        let staged = files.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(name)
        if fm.fileExists(atPath: staged.path) { return staged }
        if let cache {
            let cached = cache.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(name)
            if fm.fileExists(atPath: cached.path) { return cached }
        }
        return nil
    }

    // MARK: Games

    var nowMs: Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded()) }
    var today: String { GameFormat.day(now(), calendar: calendar) }

    /// Adds a game made in the form. An empty id gets a new UUID (lower-case, like `crypto.randomUUID()`).
    @discardableResult
    public func create(_ draft: GameRecord) async throws -> GameRecord {
        await load()
        var g = draft
        let title = g.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw GamesStoreError.invalid("Title is required") }
        g.title = title
        if g.id.isEmpty { g.raw["id"] = .string(UUID().uuidString.lowercased()) }
        guard index[g.id] == nil else { throw GamesStoreError.invalid("A game with this id already exists.") }
        let t = nowMs
        g.added = t
        g.ts = t
        if g.addedDate.isEmpty { g.addedDate = today }
        applyStatusDates(&g, from: nil)
        games.append(g)
        index[g.id] = games.count - 1
        try await commit(game: g.id)
        var events = [event(.created, g)]
        if g.status == .playing { events.append(event(GameActivity.started, g)) }
        if g.status == .completed && g.completedDate == today { events.append(event(.completed, g)) }
        if g.rating > 0 { events.append(event(GameActivity.rated, g, value: Decimal(g.rating))) }
        append(events)
        return g
    }

    /// Saves the form's edit. The caller edits a copy of the stored record, so unknown keys come along.
    public func update(_ edited: GameRecord) async throws {
        await load()
        guard let i = index[edited.id] else { throw GamesStoreError.notFound }
        let old = games[i]
        var g = edited
        g.title = g.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !g.title.isEmpty else { throw GamesStoreError.invalid("Title is required") }
        applyStatusDates(&g, from: old.status)
        g.ts = nextTs(after: old.ts)
        games[i] = g
        try await commit(game: g.id)
        var events = statusEvents(old: old, new: g)
        if g.rating != old.rating && g.rating > 0 { events.append(event(GameActivity.rated, g, value: Decimal(g.rating))) }
        if events.isEmpty { events.append(event(.edited, g)) }
        append(events)
    }

    public func setStatus(_ id: String, _ status: GameStatus) async throws {
        try await mutate(id) { g in
            guard g.status != status else { return false }
            let old = g.status
            g.status = status
            self.applyStatusDates(&g, from: old)
            return true
        } events: { old, new in self.statusEvents(old: old, new: new) }
    }

    public func setRating(_ id: String, _ rating: Double) async throws {
        let r = (min(10, max(0, rating)) * 2).rounded() / 2
        try await mutate(id) { g in
            guard g.rating != r else { return false }
            g.rating = r
            return true
        } events: { _, new in new.rating > 0 ? [self.event(GameActivity.rated, new, value: Decimal(new.rating))] : [] }
    }

    public func setFavorite(_ id: String, _ favorite: Bool) async throws {
        try await mutate(id) { g in
            guard g.favorite != favorite else { return false }
            g.favorite = favorite
            return true
        } events: { _, _ in [] }
    }

    public func setHidden(_ id: String, _ hidden: Bool) async throws {
        try await mutate(id) { g in
            guard g.hidden != hidden else { return false }
            g.hidden = hidden
            return true
        } events: { _, _ in [] }
    }

    public func delete(_ id: String) async throws {
        await load()
        guard let i = index[id] else { throw GamesStoreError.notFound }
        let g = games.remove(at: i)
        reindex()
        let doomed = screenshots.filter { $0.gameId == id }
        screenshots.removeAll { $0.gameId == id }
        for s in doomed { removeLocalFiles(.screenshots, s.filename); removeLocalFiles(.thumbs, s.thumbName) }
        // Uploads for a game that no longer exists would only leave orphans on the server.
        for change in await queue.pending(for: Self.service) {
            guard ["screenshot.upload", "cover.upload", "save.upload"].contains(change.kind),
                  let p = try? JSONDecoder().decode(FilePayload.self, from: change.payload), p.gameId == id else { continue }
            await queue.remove(change.id)
            if let kind = FileKind(rawValue: p.kindFolder) { removeLocalFiles(kind, p.filename) }
        }
        try await enqueue("game.delete", DeletePayload(id: id, at: nowMs))
        try await persist()
        append([event(.deleted, g)])
        broadcaster.send(snapshot())
    }

    // MARK: Status rules

    /// Completing without a date means today (web); first time playing sets the start date (the web never did:
    /// open question 7, decided here). Leaving "completed" keeps the date, like the web.
    func applyStatusDates(_ g: inout GameRecord, from old: GameStatus?) {
        if g.status == .completed && g.completedDate.isEmpty { g.completedDate = today }
        if g.status == .playing && g.startedDate.isEmpty && old != .playing { g.startedDate = today }
    }

    func statusEvents(old: GameRecord, new: GameRecord) -> [ActivityEvent] {
        guard old.status != new.status else { return [] }
        switch new.status {
        case .playing: return [event(GameActivity.started, new)]
        case .completed: return [event(.completed, new)]
        case .backlog: return [event(GameActivity.shelved, new)]
        }
    }

    // MARK: Tags

    @discardableResult
    public func createTag(label: String) async throws -> GameTag {
        await load()
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty else { throw GamesStoreError.invalid("Enter a name") }
        guard !tags.contains(where: { $0.label.lowercased() == l.lowercased() }) else { throw GamesStoreError.invalid("That list already exists") }
        let tag = GameTag(id: UUID().uuidString.lowercased(), label: l, hidden: false, ts: nowMs)
        tags.append(tag)
        try await enqueueTagsPut()
        try await persist()
        broadcaster.send(snapshot())
        return tag
    }

    public func setTagHidden(_ id: String, _ hidden: Bool) async throws {
        await load()
        guard let i = tags.firstIndex(where: { $0.id == id }) else { throw GamesStoreError.notFound }
        tags[i].hidden = hidden
        tags[i].ts = nextTs(after: tags[i].ts)
        try await enqueueTagsPut()
        try await persist()
        broadcaster.send(snapshot())
    }

    /// Renaming is new (the web has no rename): the label changes on the tag and on every game carrying it.
    public func renameTag(_ id: String, to label: String) async throws {
        await load()
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty else { throw GamesStoreError.invalid("Enter a name") }
        guard let i = tags.firstIndex(where: { $0.id == id }) else { throw GamesStoreError.notFound }
        let old = tags[i].label
        guard old != l else { return }
        guard !tags.contains(where: { $0.id != id && $0.label.lowercased() == l.lowercased() }) else {
            throw GamesStoreError.invalid("That list already exists")
        }
        tags[i].label = l
        tags[i].ts = nextTs(after: tags[i].ts)
        try await enqueueTagsPut()
        try await relabel(old, to: l)
    }

    /// Deleting a tag also removes its label from every game (the server does not, `app.js:1319`).
    public func deleteTag(_ id: String) async throws {
        await load()
        guard let i = tags.firstIndex(where: { $0.id == id }) else { throw GamesStoreError.notFound }
        let tag = tags.remove(at: i)
        try await enqueue("tag.delete", IdPayload(id: id))
        try await relabel(tag.label, to: nil)
    }

    private func relabel(_ old: String, to new: String?) async throws {
        var changed: [String] = []
        for i in games.indices where games[i].tags.contains(old) {
            var labels = games[i].tags
            if let new { labels = labels.map { $0 == old ? new : $0 } } else { labels.removeAll { $0 == old } }
            var seen = Set<String>()
            games[i].tags = labels.filter { seen.insert($0).inserted }
            games[i].ts = nextTs(after: games[i].ts)
            changed.append(games[i].id)
        }
        for id in changed { try await enqueuePut(id) }
        try await persist()
        broadcaster.send(snapshot())
    }

    // MARK: Files

    /// Adds a screenshot (already JPEG/PNG; HEIC converted by the caller so the hash matches the web's naming).
    public func addScreenshot(gameId: String, data: Data, ext: String, thumb: (data: Data, mime: String)?) async throws -> AddResult {
        await load()
        guard let g = game(gameId) else { throw GamesStoreError.notFound }
        let name = ScreenshotName.make(gameId: g.id, data: data, ext: ext.isEmpty ? "jpg" : ext)
        if screenshots.contains(where: { $0.filename == name }) { return .duplicate }
        try stage(.screenshots, name, data)
        var thumbMime: String?
        if let thumb {
            try stage(.thumbs, GameScreenshot.thumbName(name), thumb.data)
            thumbMime = thumb.mime
        }
        screenshots.insert(GameScreenshot(filename: name, gameId: g.id, timestamp: nowMs, pendingUpload: true), at: 0)
        try await enqueue("screenshot.upload", FilePayload(gameId: g.id, filename: name, kindFolder: FileKind.screenshots.rawValue,
                                                     mime: ScreenshotName.mime(forExtension: ext), thumbMime: thumbMime))
        try await persist()
        broadcaster.send(snapshot())
        return .added(filename: name)
    }

    /// Screenshot deletion was not in the web UI although the route exists; offered here.
    public func deleteScreenshot(_ filename: String) async throws {
        await load()
        guard let i = screenshots.firstIndex(where: { $0.filename == filename }) else { throw GamesStoreError.notFound }
        let s = screenshots.remove(at: i)
        var droppedUpload = false
        for change in await queue.pending(for: Self.service) where change.kind == "screenshot.upload" {
            if let p = try? JSONDecoder().decode(FilePayload.self, from: change.payload), p.filename == filename {
                await queue.remove(change.id)
                droppedUpload = true
            }
        }
        removeLocalFiles(.screenshots, s.filename)
        removeLocalFiles(.thumbs, s.thumbName)
        if !droppedUpload || !s.pendingUpload { try await enqueue("screenshot.delete", IdPayload(id: s.serverId)) }
        try await persist()
        broadcaster.send(snapshot())
    }

    /// A custom cover (already resized to at most 528×792 JPEG by the caller). The IGDB URL is cleared: the web
    /// prefers `coverUrl`, so leaving it would hide the custom cover everywhere (bug found in `app.js:803`).
    public func setCustomCover(gameId: String, jpeg: Data) async throws {
        await load()
        guard game(gameId) != nil else { throw GamesStoreError.notFound }
        // A new name per replacement so caches (one week, immutable) never show the old one.
        let name = "cover_\(gameId)_\(String(nowMs, radix: 36)).jpg"
        try stage(.covers, name, jpeg)
        try await enqueue("cover.upload", FilePayload(gameId: gameId, filename: name, kindFolder: FileKind.covers.rawValue,
                                                mime: "image/jpeg", thumbMime: nil))
        try await mutate(gameId, coalesce: false) { g in
            g.cover = name
            g.coverUrl = ""
            return true
        } events: { _, _ in [] }
    }

    /// Uses an IGDB (or any https) cover URL instead.
    public func setCoverURL(gameId: String, url: String) async throws {
        try await mutate(gameId) { g in
            guard g.coverUrl != url else { return false }
            g.coverUrl = url
            return true
        } events: { _, _ in [] }
    }

    public func attachSave(gameId: String, zip: Data) async throws {
        await load()
        guard let g = game(gameId) else { throw GamesStoreError.notFound }
        let taken = Set(games.filter { $0.id != gameId }.map(\.saveFile).filter { !$0.isEmpty })
        let name = SaveFileName.unique(title: g.title, platform: g.platform, gameId: gameId, taken: taken)
        try stage(.saves, name, zip)
        try await enqueue("save.upload", FilePayload(gameId: gameId, filename: name, kindFolder: FileKind.saves.rawValue,
                                               mime: "application/zip", thumbMime: nil))
        try await mutate(gameId, coalesce: false) { g in
            g.saveFile = name
            return true
        } events: { _, _ in [] }
    }

    public func removeSave(gameId: String) async throws {
        await load()
        guard let g = game(gameId), !g.saveFile.isEmpty else { throw GamesStoreError.notFound }
        let name = g.saveFile
        try await enqueue("save.delete", FilePayload(gameId: gameId, filename: name, kindFolder: FileKind.saves.rawValue,
                                               mime: "application/zip", thumbMime: nil))
        removeLocalFiles(.saves, name)
        try await mutate(gameId, coalesce: false) { g in
            g.saveFile = ""
            return true
        } events: { _, _ in [] }
    }

    /// Called by the sync once the server has a file: the staged copy moves to the cache (or goes away).
    public func uploaded(_ kind: FileKind, _ name: String) {
        let staged = filesDirectory.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: staged.path) else { return }
        if let cacheDirectory, kind != .saves {
            let dir = cacheDirectory.appendingPathComponent(kind.rawValue, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = dir.appendingPathComponent(name)
            try? fm.removeItem(at: target)
            if (try? fm.moveItem(at: staged, to: target)) != nil { return }
        }
        try? fm.removeItem(at: staged)
    }

    public func screenshotUploaded(_ filename: String) async {
        guard let i = screenshots.firstIndex(where: { $0.filename == filename }) else { return }
        screenshots[i].pendingUpload = false
        try? await persist()
        broadcaster.send(snapshot())
    }

    func stage(_ kind: FileKind, _ name: String, _ data: Data) throws {
        let dir = filesDirectory.appendingPathComponent(kind.rawValue, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dir.appendingPathComponent(name), options: .atomic)
    }

    func removeLocalFiles(_ kind: FileKind, _ name: String) {
        guard !name.isEmpty, !name.contains("/") else { return }
        for root in [filesDirectory, cacheDirectory].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent(name))
        }
    }

    // MARK: Activity

    /// A play session ("Log session"): minutes actually played, for the statistics (dossier §9.1).
    /// `at` may be any past day: the log is in writing order, every reader sorts or sums by date. With an `id` (a
    /// session Claude logged) an id already in the log, removed or not, is not written again; returns whether it was.
    @discardableResult
    public func logSession(gameId: String, minutes: Int, at: Date, id: UUID? = nil) async throws -> Bool {
        await load()
        guard let g = game(gameId) else { throw GamesStoreError.notFound }
        try Self.checkMinutes(minutes)
        if let id, try log.readAll().events.contains(where: { $0.id == id }) { return false }
        try log.append(ActivityEvent(id: id ?? UUID(), section: .games, kind: .played, itemId: g.id, title: g.title, at: at,
                                     value: Decimal(minutes)))
        activityChanged()
        return true
    }

    /// Removes one logged session (a `.removed` event is appended; the log is never rewritten). False when it was
    /// already removed; throws when there is no such session.
    @discardableResult
    public func removeSession(_ id: UUID) async throws -> Bool {
        await load()
        let (session, removed) = try loggedSession(id)
        guard !removed else { return false }
        try log.append(removal(of: session))
        activityChanged()
        return true
    }

    /// Corrects a session's length or time: the old one is removed and the new one logged, in one write.
    public func replaceSession(_ id: UUID, minutes: Int, at: Date) async throws {
        await load()
        try Self.checkMinutes(minutes)
        let (old, removed) = try loggedSession(id)
        guard !removed else { throw GamesStoreError.sessionNotFound }
        try log.append([removal(of: old),
                        ActivityEvent(section: .games, kind: .played, itemId: old.itemId, title: game(old.itemId)?.title ?? old.title,
                                      at: at, value: Decimal(minutes))])
        activityChanged()
    }

    private static func checkMinutes(_ minutes: Int) throws {
        guard minutes > 0, minutes <= 24 * 60 else { throw GamesStoreError.invalid("Enter between 1 and 1440 minutes") }
    }

    private func loggedSession(_ id: UUID) throws -> (session: ActivityEvent, removed: Bool) {
        let all = try log.readAll().events
        guard let session = all.first(where: { $0.id == id && $0.section == .games && $0.kind == .played }) else {
            throw GamesStoreError.sessionNotFound
        }
        return (session, all.contains { $0.kind == .removed && $0.removes == id })
    }

    private func removal(of e: ActivityEvent) -> ActivityEvent {
        ActivityEvent(section: .games, kind: .removed, itemId: e.itemId, title: e.title, at: now(), value: nil, removes: e.id)
    }

    private func activityChanged() {
        activityRevision += 1
        broadcaster.send(snapshot())
    }

    /// Every event of the section, oldest first.
    public func allActivity() -> [ActivityEvent] {
        ((try? log.read().events) ?? []).filter { $0.section == .games }
    }

    /// One game's events, newest first.
    public func activity(for gameId: String) -> [ActivityEvent] {
        GameStats.newestFirst(allActivity().filter { $0.itemId == gameId })
    }

    /// The log's lines the server has not received yet, removals included (activity sync, see HalfFrogAdapter). Lines
    /// are only ever appended, so a past-dated session is simply the newest line.
    func unsentActivity() -> (events: [ActivityEvent], total: Int) {
        let all = (try? log.readAll().events) ?? []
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

    func event(_ kind: ActivityKind, _ g: GameRecord, value: Decimal? = nil) -> ActivityEvent {
        ActivityEvent(section: .games, kind: kind, itemId: g.id, title: g.title, at: now(), value: value)
    }

    func append(_ events: [ActivityEvent]) {
        try? log.append(events)
    }

    // MARK: Sync support

    /// Applies a server state (`/api/sync/state`) with HalfFrog's merge rule. Ids with queued changes are left
    /// alone. Local records that must go up are queued; their ids are returned.
    @discardableResult
    public func merge(_ state: HalfFrogAPI.SyncState, pending: Set<String>) async throws -> [String] {
        await load()
        let nowMs = self.nowMs
        let plan = HalfFrogMerge.plan(local: games, remote: state.games, tombstones: state.deletedGames, pending: pending,
                                      full: state.full, now: nowMs)
        for g in plan.pull {
            if let i = index[g.id] { games[i] = g } else { games.append(g); index[g.id] = games.count - 1 }
        }
        if !plan.deleteLocal.isEmpty {
            let gone = Set(plan.deleteLocal)
            games.removeAll { gone.contains($0.id) }
            screenshots.removeAll { gone.contains($0.gameId) && !$0.pendingUpload }
        }
        reindex()

        // Tags: same rule; a tag push sends the whole list, like the web.
        let tagOps = await queue.pending(for: Self.service).contains { $0.kind == "tags.put" || $0.kind == "tag.delete" }
        let tagPending = tagOps ? Set(tags.map(\.id)) : []
        let tagPlan = HalfFrogMerge.plan(local: tags, remote: state.tags, tombstones: state.deletedTags, pending: tagPending,
                                         full: state.full, now: nowMs)
        for t in tagPlan.pull {
            if let i = tags.firstIndex(where: { $0.id == t.id }) { tags[i] = t } else { tags.append(t) }
        }
        tags.removeAll { tagPlan.deleteLocal.contains($0.id) }
        tags.sort { $0.label.localizedLowercase < $1.label.localizedLowercase }

        mergeScreenshots(state)

        for g in plan.push { try await enqueuePut(g.id) }
        if !tagPlan.push.isEmpty { try await enqueueTagsPut() }
        meta.cursor = state.cursor
        if state.full { meta.needsFullPull = false }
        try await persist()
        broadcaster.send(snapshot())
        return plan.push.map(\.id)
    }

    func mergeScreenshots(_ state: HalfFrogAPI.SyncState) {
        if state.full {
            let pendingLocal = screenshots.filter(\.pendingUpload)
            let remoteNames = Set(state.screenshots.map(\.filename))
            screenshots = state.screenshots + pendingLocal.filter { !remoteNames.contains($0.filename) }
        } else {
            for s in state.screenshots {
                if let i = screenshots.firstIndex(where: { $0.filename == s.filename }) { screenshots[i] = s } else { screenshots.append(s) }
            }
        }
        // A tombstone removes a screenshot only if it is newer than it: a deleted file uploaded again (same
        // content, same name, same id) must come back (dossier bug 8.4).
        var tombs: [String: Int64] = [:]
        for t in state.deletedScreenshots { tombs[t.id] = max(tombs[t.id] ?? 0, t.timestamp) }
        if !tombs.isEmpty {
            screenshots.removeAll { s in
                guard !s.pendingUpload, let t = tombs[s.serverId] else { return false }
                return t >= s.timestamp
            }
        }
        screenshots.sort { $0.timestamp > $1.timestamp }
    }

    /// What the server said to `POST /api/games`.
    public func applyPut(id: String, outcome: HalfFrogAPI.PutOutcome) async {
        switch outcome {
        case .stored(let ts):
            guard let i = index[id] else { return }
            if ts > 0, games[i].ts != ts { games[i].ts = ts }
        case .older(let copy):
            if let copy, copy.id == id {
                if let i = index[id] { games[i] = copy } else { games.append(copy); reindex() }
            } else {
                // The live Worker does not say what won: read everything again on the next pull (bug 8.1).
                meta.needsFullPull = true
            }
        case .deleted:
            if let i = index[id] {
                games.remove(at: i)
                reindex()
                screenshots.removeAll { $0.gameId == id && !$0.pendingUpload }
            }
        }
        try? await persist()
        broadcaster.send(snapshot())
    }

    public func applyDelete(id: String, outcome: HalfFrogAPI.DeleteOutcome) async {
        guard case .newer(let copy) = outcome else { return }
        if let copy, copy.id == id {
            if let i = index[id] { games[i] = copy } else { games.append(copy); reindex() }
        } else {
            meta.needsFullPull = true
        }
        try? await persist()
        broadcaster.send(snapshot())
    }

    public func requestFullPull() async {
        meta.needsFullPull = true
        try? await saveMeta()
    }

    public func tagsForPush() -> [GameTag] { tags }

    /// Forget the server copy (logout or another server): the next pull starts from scratch.
    public func resetSyncState() async {
        meta.cursor = 0
        meta.needsFullPull = true
        try? await saveMeta()
    }

    // MARK: Internals

    struct IdPayload: Codable { let id: String }
    struct DeletePayload: Codable { let id: String; let at: Int64 }
    struct FilePayload: Codable {
        let gameId: String
        let filename: String
        let kindFolder: String
        let mime: String
        let thumbMime: String?
    }

    private func mutate(_ id: String, coalesce: Bool = true, _ change: (inout GameRecord) -> Bool,
                        events: (GameRecord, GameRecord) -> [ActivityEvent]) async throws {
        await load()
        guard let i = index[id] else { throw GamesStoreError.notFound }
        let old = games[i]
        var g = old
        guard change(&g) else { return }
        g.ts = nextTs(after: old.ts)
        games[i] = g
        try await commit(game: id, coalesce: coalesce)
        append(events(old, g))
    }

    /// Never reuse a stale `_ts`: a new edit is always later than the stored one, and never more than the
    /// server's tolerance ahead of now.
    func nextTs(after old: Int64?) -> Int64 {
        let t = nowMs
        guard let old, old >= t else { return t }
        return min(old + 1, t + HalfFrogMerge.clockToleranceMs - 1)
    }

    private func commit(game id: String, coalesce: Bool = true) async throws {
        try await enqueuePut(id, coalesce: coalesce)
        try await persist()
        broadcaster.send(snapshot())
    }

    private func enqueuePut(_ id: String, coalesce: Bool = true) async throws {
        // The put reads the game when it is sent, so a put already last in the queue covers this change too.
        if coalesce, let last = await queue.pending(for: Self.service).last, last.kind == "game.put",
           let p = try? JSONDecoder().decode(IdPayload.self, from: last.payload), p.id == id { return }
        try await enqueue("game.put", IdPayload(id: id))
    }

    private func enqueueTagsPut() async throws {
        try await enqueue("tags.put", IdPayload(id: "tags"))
    }

    private func enqueue<P: Encodable>(_ kind: String, _ payload: P) async throws {
        let data = try JSONEncoder().encode(payload)
        try await queue.enqueue(PendingChange(service: Self.service, kind: kind, payload: data, createdAt: now()))
    }

    private func persist() async throws {
        try await mirrors.save(games, service: Self.service, collection: "games")
        try await mirrors.save(tags, service: Self.service, collection: "tags")
        try await mirrors.save(screenshots, service: Self.service, collection: "screenshots")
        try await saveMeta()
    }

    private func saveMeta() async throws {
        try await mirrors.save([meta], service: Self.service, collection: "meta")
    }

    private func reindex() {
        index = [:]
        for (i, g) in games.enumerated() { index[g.id] = i }
    }
}
