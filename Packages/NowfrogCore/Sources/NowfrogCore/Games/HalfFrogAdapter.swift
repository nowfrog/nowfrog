import Foundation

/// Where the HalfFrog adapter finds its server and tokens (the app: endpoints + Keychain).
public protocol HalfFrogSession: Sendable {
    func baseURL() async -> URL?
    /// The 7-day API token.
    func apiToken() async -> String?
    /// The asset token for `/assets/*?token=` (stable for 30 days).
    func assetToken() async -> String?
    func save(apiToken: String?, assetToken: String?) async
}

/// Sends the Games section's queued changes to the HalfFrog Worker and pulls its delta (dossier §5).
public struct HalfFrogAdapter: ServiceAdapter {
    public let service = ServiceID.halffrog
    let store: GamesStore
    let queue: SyncQueue
    let session: HalfFrogSession
    let transport: HTTPTransport
    let now: @Sendable () -> Date

    public init(store: GamesStore, queue: SyncQueue, session: HalfFrogSession, transport: HTTPTransport,
                now: @escaping @Sendable () -> Date) {
        self.store = store
        self.queue = queue
        self.session = session
        self.transport = transport
        self.now = now
    }

    func client() async throws -> HalfFrogAPI {
        guard let base = await session.baseURL() else { throw APIError.rejected(status: 0, message: "No server address set") }
        guard let token = await session.apiToken() else { throw APIError.unauthorized }
        return HalfFrogAPI(api: APIClient(baseURL: base, auth: .bearer(token), transport: transport))
    }

    typealias IdPayload = GamesStore.IdPayload
    typealias FilePayload = GamesStore.FilePayload

    public func push(_ change: PendingChange) async throws {
        let api = try await client()
        let decoder = JSONDecoder()
        switch change.kind {
        case "game.put":
            let p = try decoder.decode(IdPayload.self, from: change.payload)
            // Deleted here since it was queued: the delete that follows covers it.
            guard let g = await store.game(p.id) else { return }
            let r = try await api.putGame(g)
            await store.applyPut(id: p.id, outcome: r.outcome)
        case "game.delete":
            let p = try decoder.decode(GamesStore.DeletePayload.self, from: change.payload)
            let r = try await api.deleteGame(id: p.id, at: p.at)
            await store.applyDelete(id: p.id, outcome: r)
        case "tags.put":
            try await api.putTags(await store.tagsForPush())
        case "tag.delete":
            let p = try decoder.decode(IdPayload.self, from: change.payload)
            try await api.deleteTag(id: p.id)
        case "screenshot.upload":
            let p = try decoder.decode(FilePayload.self, from: change.payload)
            guard let file = await store.localFile(.screenshots, p.filename) else {
                throw APIError.rejected(status: 0, message: "The screenshot file is missing on this iPhone")
            }
            try await api.uploadScreenshot(try Data(contentsOf: file), gameId: p.gameId, filename: p.filename, mime: p.mime)
            let thumbName = GameScreenshot.thumbName(p.filename)
            if let thumb = await store.localFile(.thumbs, thumbName) {
                // Like the web, a failed thumbnail does not fail the screenshot (the server falls back to the original).
                do {
                    try await api.uploadThumb(try Data(contentsOf: thumb), filename: thumbName, mime: p.thumbMime ?? "image/webp")
                    await store.uploaded(.thumbs, thumbName)
                } catch APIError.offline {
                    // keep the staged thumb; the screenshot itself is safe
                } catch {}
            }
            await store.uploaded(.screenshots, p.filename)
            await store.screenshotUploaded(p.filename)
        case "screenshot.delete":
            let p = try decoder.decode(IdPayload.self, from: change.payload)
            try await api.deleteScreenshot(serverId: p.id)
        case "cover.upload":
            let p = try decoder.decode(FilePayload.self, from: change.payload)
            guard let file = await store.localFile(.covers, p.filename) else {
                throw APIError.rejected(status: 0, message: "The cover file is missing on this iPhone")
            }
            try await api.uploadCover(try Data(contentsOf: file), filename: p.filename)
            await store.uploaded(.covers, p.filename)
        case "save.upload":
            let p = try decoder.decode(FilePayload.self, from: change.payload)
            guard let file = await store.localFile(.saves, p.filename) else {
                throw APIError.rejected(status: 0, message: "The save file is missing on this iPhone")
            }
            _ = try await api.uploadSave(try Data(contentsOf: file), gameId: p.gameId, filename: p.filename)
            await store.uploaded(.saves, p.filename)
        case "save.delete":
            let p = try decoder.decode(FilePayload.self, from: change.payload)
            try await api.deleteSave(gameId: p.gameId, filename: p.filename)
        default:
            throw APIError.rejected(status: 0, message: "Unknown change \(change.kind)")
        }
    }

    public func pull() async throws {
        var api = try await client()
        api = await refreshTokens(api)
        let since = await store.needsFullPull ? 0 : await store.cursor
        let state = try await api.syncState(since: since)
        try await store.merge(state, pending: Self.pendingIds(await queue.pending(for: service)))
        await sendActivity(api)
    }

    /// Ids whose queued changes must not be overwritten by the pull (`planMerge` pending).
    static func pendingIds(_ changes: [PendingChange]) -> Set<String> {
        var ids = Set<String>()
        for c in changes where c.kind == "game.put" || c.kind == "game.delete" {
            if let p = try? JSONDecoder().decode(IdPayload.self, from: c.payload) { ids.insert(p.id) }
        }
        return ids
    }

    /// The API token lasts 7 days and the live Worker has no refresh: renew it when 2 days are left (patched
    /// Worker), and renew the asset token from `/api/auth/check` when it is missing or within 30 days of expiry.
    func refreshTokens(_ api: HalfFrogAPI) async -> HalfFrogAPI {
        var api = api
        let current = await session.apiToken()
        if let token = current, let exp = JWTPeek.expiry(token), exp.timeIntervalSince(now()) < 2 * 86_400,
           let fresh = try? await api.refresh() {
            await session.save(apiToken: fresh.token, assetToken: fresh.assetToken)
            api = HalfFrogAPI(api: APIClient(baseURL: api.api.baseURL, auth: .bearer(fresh.token), transport: transport))
        }
        let asset = await session.assetToken()
        let assetExp = asset.flatMap(JWTPeek.expiry)
        if asset == nil || (assetExp.map { $0.timeIntervalSince(now()) < 30 * 86_400 } ?? true) {
            if let check = try? await api.check(), check.valid, let a = check.assetToken {
                await session.save(apiToken: await session.apiToken(), assetToken: a)
            }
        }
        return api
    }

    /// Activity events go to the patched Worker (dossier §9.1); the live one answers 404 and the events wait. Lines go
    /// in file order: runs of events in batches, each removal as a delete of the event it takes back.
    func sendActivity(_ api: HalfFrogAPI) async {
        guard await !store.activityRouteMissing() else { return }
        let (events, total) = await store.unsentActivity()
        guard !events.isEmpty else { return }
        var sent = total - events.count
        var rest = events[...]
        while let first = rest.first {
            let chunk = first.kind == .removed ? rest.prefix(1) : rest.prefix(200).prefix { $0.kind != .removed }
            do {
                if first.kind == .removed {
                    if let id = first.removes { try await api.deleteActivity(id: id) }
                } else {
                    try await api.postActivity(Array(chunk))
                }
                rest = rest.dropFirst(chunk.count)
                sent += chunk.count
                await store.markActivitySent(upTo: sent)
            } catch APIError.rejected(let status, _) where status == 404 || status == 405 {
                await store.noteActivityRouteMissing()
                return
            } catch {
                return
            }
        }
    }
}
