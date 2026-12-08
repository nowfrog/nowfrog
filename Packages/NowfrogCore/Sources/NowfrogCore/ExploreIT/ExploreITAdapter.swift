import Foundation

/// Sends the ExploreIT section's queued changes to the Worker and mirrors the whole library back (dossier §10).
/// Only the normal routes are used (`POST/PUT/DELETE /api/photos`, settings), never the PC sync ones, so the
/// desktop's two-way sync keeps working (§6.4).
public struct ExploreITAdapter: ServiceAdapter {
    public let service = ServiceID.exploreit
    let store: ExploreStore
    let queue: SyncQueue
    let session: ExploreSession
    let transport: HTTPTransport
    let now: @Sendable () -> Date

    /// The web renews a token once it is more than 7 days old (fewer than 23 of its 30 days left).
    public static let renewBelow: TimeInterval = 23 * 86_400

    public init(store: ExploreStore, queue: SyncQueue, session: ExploreSession, transport: HTTPTransport,
                now: @escaping @Sendable () -> Date) {
        self.store = store
        self.queue = queue
        self.session = session
        self.transport = transport
        self.now = now
    }

    func client() async throws -> ExploreITAPI {
        guard let base = await session.baseURL() else { throw APIError.rejected(status: 0, message: "No server address set") }
        guard let token = await session.token() else { throw APIError.unauthorized }
        return ExploreITAPI(api: APIClient(baseURL: base, auth: .bearer(token), transport: transport))
    }

    typealias IdPayload = ExploreStore.IdPayload
    typealias SettingPayload = ExploreStore.SettingPayload

    public func push(_ change: PendingChange) async throws {
        let api = try await client()
        let decoder = JSONDecoder()
        switch change.kind {
        case "photo.upload":
            let p = try decoder.decode(IdPayload.self, from: change.payload)
            // Deleted on this phone before it went: nothing to send.
            guard let photo = await store.photo(p.id), photo.pendingUpload else { return }
            guard let file = await store.uploadFile(p.id) else {
                throw APIError.rejected(status: 0, message: "The photo file is missing on this iPhone")
            }
            let ext = (photo.filename as NSString).pathExtension
            let server = try await api.upload(try Data(contentsOf: file), filename: photo.filename,
                                              mime: ExploreITAPI.mime(forExtension: ext), hashtags: photo.hashtags,
                                              rating: photo.rating, id: photo.id)
            await store.applyUploaded(localId: photo.id, server: server, sentHashtags: photo.hashtags, sentRating: photo.rating)
        case "photo.put":
            let p = try decoder.decode(IdPayload.self, from: change.payload)
            guard let photo = await store.photo(p.id), !photo.pendingUpload else { return }
            do {
                try await api.update(id: photo.id, hashtags: photo.hashtags, rating: photo.rating, timestamp: photo.timestamp)
            } catch APIError.rejected(let status, _) where status == 404 {
                await store.removeMissing(photo.id)
            }
        case "photo.delete":
            let p = try decoder.decode(IdPayload.self, from: change.payload)
            do {
                try await api.delete(id: p.id)
            } catch APIError.rejected(let status, _) where status == 404 {
                // Already gone (the patched Worker answers 404 for unknown ids: bug B17).
            }
        case "setting.put":
            let p = try decoder.decode(SettingPayload.self, from: change.payload)
            guard let v = await store.settingForPush(p.key) else { return }
            try await api.putSetting(p.key, value: v.value ?? "", timestamp: v.timestamp)
        default:
            throw APIError.rejected(status: 0, message: "Unknown change \(change.kind)")
        }
    }

    public func pull() async throws {
        let api = await renewIfDue(try await client())
        let photos = try await api.photos()
        var settings: [String: ExploreSettingValue] = [:]
        for key in ExploreSettingKey.all {
            settings[key] = try await api.setting(key)
        }
        try await store.merge(photos: photos, settings: settings)
    }

    /// Sliding renewal like the web (`AuthContext.tsx`): not on every launch, because a new token would make every
    /// cached image URL new for the PWA.
    func renewIfDue(_ api: ExploreITAPI) async -> ExploreITAPI {
        guard let token = await session.token(), let exp = JWTPeek.expiry(token),
              exp.timeIntervalSince(now()) < Self.renewBelow, exp > now(),
              let fresh = try? await api.refresh() else { return api }
        await session.save(token: fresh)
        return ExploreITAPI(api: APIClient(baseURL: api.api.baseURL, auth: .bearer(fresh), transport: transport))
    }
}
