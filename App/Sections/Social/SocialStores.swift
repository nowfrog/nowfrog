import Foundation
import UIKit
import NowfrogCore

/// The Queue section's store, one per process: the screens, the sync engine and the App Intents (Shortcuts bulk upload)
/// share it, so a post added from a Shortcut shows up at once in an open Queue screen.
final class SocialStores: Sendable {
    static let shared = SocialStores()

    let store: SocialStore
    let uploader = URLSessionSocialUploader()
    /// Changes made before the app's environment exists (a Shortcut that launched the app in the background).
    private let outbox: JSONFileStore

    /// The app's environment (queue, engine, credentials). Set by `AppEnvironment.init`.
    @MainActor private static weak var environment: AppEnvironment?

    private init() {
        let fm = FileManager.default
        let folders = LocalFolders(documents: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                                   support: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        let state = JSONFileStore(directory: folders.stateDirectory)
        outbox = state
        store = SocialStore(mirrors: MirrorStore(store: state), metaStore: state,
                            stagingDirectory: folders.stateDirectory.appendingPathComponent("social-staging", isDirectory: true),
                            activityDirectory: folders.url(.social), now: { Date() })
    }

    /// The sync engine's adapter for BufferBuddy.
    var adapter: SocialAdapter {
        SocialAdapter(store: store, uploader: uploader,
                      api: { await SocialStores.currentAPI() },
                      pendingChanges: { await SocialStores.pendingChanges() },
                      onPulled: { _ in await SocialStores.shared.reindex() })
    }

    /// Called once by `AppEnvironment.init`: loads the offline copy and indexes it for search.
    @MainActor static func connect(_ env: AppEnvironment) {
        environment = env
        Task {
            await shared.store.load()
            await shared.drainOutbox(into: env.queue)
            await shared.store.setPending(await env.queue.pending(for: .bufferbuddy))
            await shared.reindex()
        }
    }

    private static let outboxName = "social-outbox"
    private static let outboxLock = NSLock()

    private func drainOutbox(into queue: SyncQueue) async {
        let changes = Self.outboxLock.withLock { (try? outbox.read([PendingChange].self, name: Self.outboxName)) ?? [] }
        guard !changes.isEmpty else { return }
        var left: [PendingChange] = []
        for c in changes {
            do { try await queue.enqueue(c) } catch { left.append(c) }
        }
        Self.outboxLock.withLock { try? outbox.write(left, name: Self.outboxName) }
    }

    private func saveToOutbox(_ change: PendingChange) throws {
        try Self.outboxLock.withLock {
            var all = (try? outbox.read([PendingChange].self, name: Self.outboxName)) ?? []
            all.append(change)
            try outbox.write(all, name: Self.outboxName)
        }
    }

    @MainActor static func currentAPI() async -> SocialAPI? {
        guard let env = environment, await env.isLoggedIn(.bufferbuddy), let client = await env.api(for: .bufferbuddy) else { return nil }
        return SocialAPI(client: client)
    }

    @MainActor static func pendingChanges() async -> [PendingChange] {
        await environment?.queue.pending(for: .bufferbuddy) ?? []
    }

    func reindex() async {
        let items = await store.searchItems()
        guard let env = await SocialStores.env() else { return }
        await env.search.replace(section: .social, items: items)
    }

    @MainActor static func env() -> AppEnvironment? { environment }

    // MARK: Writes (offline-safe)

    /// Shows the change at once, queues it for the server, and tries to send it now.
    /// Before the environment exists the change waits in an outbox, moved to the sync queue at launch.
    func perform(_ op: SocialOp, syncNow: Bool = true) async throws {
        await store.load()
        let change = try await store.record(op)
        do {
            if let env = await SocialStores.env() {
                try await env.queue.enqueue(change)
            } else {
                try saveToOutbox(change)
                return
            }
        } catch {
            await store.forget(change.id)
            throw error
        }
        await reindex()
        if syncNow { Task { await SocialStores.shared.syncSoon() } }
    }

    /// Sends what is queued; runs again while new changes arrived during the previous run (bulk uploads from Shortcuts).
    func syncSoon() async {
        guard let env = await SocialStores.env() else { return }
        for _ in 0..<3 {
            await env.sync(.bufferbuddy)
            let left = await env.queue.pendingCount(for: .bufferbuddy)
            let state = await env.monitor.status(.bufferbuddy).state
            if left == 0 { break }
            if case .error = state { break }
            if state == .offline || state == .loginExpired { break }
        }
    }

    // MARK: Online-only actions

    enum Online: LocalizedError {
        case notLoggedIn

        var errorDescription: String? { "Log in to BufferBuddy first (Settings › Connections)." }
    }

    func api() async throws -> (SocialAPI, Int) {
        guard let api = await SocialStores.currentAPI() else { throw Online.notLoggedIn }
        let v: Int
        if let known = await store.apiVersion { v = known } else {
            v = try await api.version()
            await store.setVersion(v)
        }
        return (api, v)
    }

    // MARK: Login

    static func logIn(base: URL, transport: any HTTPTransport, password: String) async throws -> String {
        let client = APIClient(baseURL: base, auth: .none, transport: transport)
        let name = await MainActor.run { UIDevice.current.name }
        return try await SocialAPI.login(client: client, password: password, deviceName: "nowfrog · \(name)")
    }

    // MARK: Staging media

    /// Copies a picked file into staging, converting what the server does not accept (HEIC → JPEG).
    func stage(file url: URL) async throws -> SocialLocalMedia {
        let ext = url.pathExtension.lowercased()
        if let t = SocialStore.mediaType(forExtension: ext) {
            return try await store.stage(file: url, type: t.kind, mimeType: t.mime)
        }
        // Any other image (HEIC, TIFF…) becomes a JPEG.
        let data = try Data(contentsOf: url)
        return try await stage(imageData: data)
    }

    func stage(imageData data: Data) async throws -> SocialLocalMedia {
        if let kind = Self.sniff(data) { return try await store.stage(data: data, type: .image, mimeType: kind) }
        guard let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try await store.stage(data: jpeg, type: .image, mimeType: "image/jpeg")
    }

    /// JPEG/PNG/GIF/WebP by their first bytes; anything else needs converting.
    static func sniff(_ d: Data) -> String? {
        let b = [UInt8](d.prefix(12))
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return nil
    }
}

/// Streams a staged file to BufferBuddy from disk: BufferBuddy 2 takes the raw file, the first version multipart.
struct URLSessionSocialUploader: SocialUploader {
    func upload(file: URL, mimeType: String, fileName: String, client: APIClient, version: Int) async throws -> SocialMedia {
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.intValue ?? 0
        let limit = mimeType.hasPrefix("video/") ? 100 * 1024 * 1024 : 10 * 1024 * 1024
        if size > limit {
            throw APIError.rejected(status: 413, message: mimeType.hasPrefix("video/") ? "Video larger than 100 MB" : "Photo larger than 10 MB")
        }
        var token: String?
        if case .bearer(let t) = client.auth { token = t }
        let spec = SocialUploadRequest.make(baseURL: client.baseURL, token: token, version: version, mimeType: mimeType, fileSize: size)
        var bodyFile = file
        var temp: URL?
        if let boundary = spec.multipartBoundary {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
            try SocialMultipart.write(file: file, fileName: fileName, mimeType: mimeType, boundary: boundary, to: out)
            bodyFile = out
            temp = out
        }
        defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
        var request = URLRequest(url: spec.url)
        request.httpMethod = spec.method
        request.timeoutInterval = 600
        for (k, v) in spec.headers { request.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.upload(for: request, fromFile: bodyFile)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
                throw APIError.offline
            default:
                throw APIError.decoding(error.localizedDescription)
            }
        }
        let http = response as? HTTPURLResponse
        return try SocialUploadRequest.result(status: http?.statusCode ?? 0,
                                              contentType: http?.value(forHTTPHeaderField: "Content-Type"), body: data)
    }
}
