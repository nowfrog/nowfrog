import Foundation

/// Where the SmileAI adapter finds its server and token (the app: endpoints + Keychain).
public protocol SmileAISession: Sendable {
    func baseURL() async -> URL?
    func token() async -> String?
}

/// Sends one staged file. The app streams it from disk with progress; tests and the default read it into memory.
public protocol SmileUploading: Sendable {
    func upload(file: URL, name: String, folder: SmileFolder, mime: String, base: URL, token: String) async throws -> SmileUploadResult
}

public struct TransportSmileUploader: SmileUploading {
    let transport: HTTPTransport

    public init(transport: HTTPTransport) {
        self.transport = transport
    }

    public func upload(file: URL, name: String, folder: SmileFolder, mime: String, base: URL, token: String) async throws -> SmileUploadResult {
        let data = try Data(contentsOf: file)
        let api = SmileAIAPI(api: APIClient(baseURL: base, auth: .bearer(token), transport: transport))
        return try await api.upload(data, name: name, folder: folder, mime: mime)
    }
}

/// Sends SmileAI's queued changes to the cloud and refreshes the mirror (gallery, Shorts, favourites, storage).
public struct SmileAIAdapter: ServiceAdapter {
    public let service = ServiceID.smileai
    let store: SmileAIStore
    let queue: SyncQueue
    let session: SmileAISession
    let transport: HTTPTransport
    let uploader: SmileUploading
    let now: @Sendable () -> Date

    public init(store: SmileAIStore, queue: SyncQueue, session: SmileAISession, transport: HTTPTransport,
                uploader: SmileUploading, now: @escaping @Sendable () -> Date) {
        self.store = store
        self.queue = queue
        self.session = session
        self.transport = transport
        self.uploader = uploader
        self.now = now
    }

    func credentials() async throws -> (base: URL, token: String) {
        guard let base = await session.baseURL() else { throw APIError.rejected(status: 0, message: "No server address set") }
        guard let token = await session.token() else { throw APIError.unauthorized }
        return (base, token)
    }

    func client() async throws -> SmileAIAPI {
        let c = try await credentials()
        return SmileAIAPI(api: APIClient(baseURL: c.base, auth: .bearer(c.token), transport: transport))
    }

    public func push(_ change: PendingChange) async throws {
        let p = try JSONDecoder().decode(SmileAIStore.Payload.self, from: change.payload)
        guard let (_, name) = SmileMedia.split(p.key) else { throw APIError.rejected(status: 0, message: "Bad item \(p.key)") }
        switch change.kind {
        case "ai.categorize":
            // Deleted since it was queued: nothing to tag.
            guard let m = await store.media(p.key) else { return }
            try await client().categorize(name: m.name, tag: m.tag, model: m.model, prompt: m.prompt)
        case "ai.delete":
            try await client().delete(name: name)
        case "short.delete":
            try await client().deleteShorts(names: [name])
        case "favorite.set":
            let sent = try await client().setFavorite(key: p.key, on: p.on ?? false)
            if !sent { await store.noteFavoritesRouteMissing() }
        case "upload":
            try await upload(p)
        default:
            throw APIError.rejected(status: 0, message: "Unknown change \(change.kind)")
        }
    }

    func upload(_ p: SmileAIStore.Payload) async throws {
        guard var m = await store.media(p.key), m.pendingUpload else { return }
        let c = try await credentials()
        var key = p.key
        for attempt in 0..<2 {
            guard let file = await store.localFile(key) else {
                throw APIError.rejected(status: 0, message: "The file of \(m.name) is missing on this iPhone")
            }
            do {
                let result = try await uploader.upload(file: file, name: m.name, folder: m.folder, mime: p.mime ?? SmileNames.mime(m.name),
                                                       base: c.base, token: c.token)
                await store.uploadSucceeded(key, result)
                return
            } catch APIError.rejected(let status, let message) where status == 409 && attempt == 0 {
                // Same name on the server already (another device, the PC sync): upload under the next free name.
                guard let renamed = try await store.renamePending(key) else {
                    throw APIError.rejected(status: status, message: message)
                }
                m = renamed
                key = renamed.key
            }
        }
    }

    public func pull() async throws {
        let api = try await client()
        let storage = try await api.storage()
        let gallery = try await api.gallery()
        let shorts = try await api.shorts()
        let favorites = try await api.favorites()
        try await store.merge(SmileServerState(gallery: gallery.items, shorts: shorts, promptsSupported: gallery.promptsSupported,
                                               favorites: favorites, storage: storage))
        await sendActivity(api)
    }

    /// Activity events go to the patched server (`POST /api/activity`); the live one has no route and they wait.
    func sendActivity(_ api: SmileAIAPI) async {
        guard await !store.activityRouteMissing() else { return }
        let (events, total) = await store.unsentActivity()
        guard !events.isEmpty else { return }
        var sent = total - events.count
        for start in stride(from: 0, to: events.count, by: 200) {
            let chunk = Array(events[start..<min(start + 200, events.count)])
            do {
                guard try await api.postActivity(chunk) else {
                    await store.noteActivityRouteMissing()
                    return
                }
                sent += chunk.count
                await store.markActivitySent(upTo: sent)
            } catch {
                return
            }
        }
    }
}
