import Foundation

/// SF remoteImages.ts: images YouTube Music does not give with the data (photos of artists taken from the history,
/// covers of moods and genres): asked one at a time and saved in remote_images. A found one is asked again after
/// `ttlMs`; a missing one after `missRetryMs`. A network error is not saved: next time it is retried.
public enum RemoteImages {
    public static let ttlMs: Int64 = 14 * DiscoveryPeriods.dayMs
    public static let missRetryMs: Int64 = 3 * DiscoveryPeriods.dayMs
    /// Simultaneous requests at most.
    public static let concurrency = 3

    /// To be asked: never asked, or the saved result expired.
    public static func stale(_ cached: CachedRemoteImage?, now: Int64) -> Bool {
        guard let cached else { return true }
        let ttl = cached.url != nil ? ttlMs : missRetryMs
        return now - cached.fetchedAt >= ttl
    }

    /// Known images: the url, nil when YouTube has none; an absent key is not known yet (arriving or error).
    public typealias Known = [String: String?]

    public struct Deps: Sendable {
        public var library: any RemoteImageStore
        /// Url of the image for the key; nil = YouTube has none. A throw = network error, not saved.
        public var fetch: @Sendable (String) async throws -> String?
        public var now: @Sendable () -> Int64
        public var concurrency: Int
        public init(library: any RemoteImageStore, fetch: @escaping @Sendable (String) async throws -> String?,
                    now: @escaping @Sendable () -> Int64, concurrency: Int = RemoteImages.concurrency) {
            self.library = library; self.fetch = fetch; self.now = now; self.concurrency = concurrency
        }
    }

    @DiscoveryActor
    private final class State {
        var images: Known = [:]
        var queue: [String] = []
    }

    /// Reads the cached images (at once to `onChange`, expired ones too: better the old than nothing), then asks
    /// YouTube for the missing or expired ones, in key order, and calls `onChange` after each. `isCancelled` stops the
    /// requests not yet started (screen closed).
    @DiscoveryActor
    public static func load(_ kind: RemoteImageKind, keys: [String], deps: Deps,
                            onChange: @escaping @DiscoveryActor @Sendable (Known) -> Void,
                            isCancelled: @escaping @DiscoveryActor @Sendable () -> Bool = { false }) async throws {
        var seen = Set<String>()
        let unique = keys.filter { seen.insert($0).inserted }
        let cached = try await deps.library.remoteImages(kind, unique)
        let state = State()
        for (key, c) in cached { state.images[key] = .some(c.url) }
        if isCancelled() { return }
        onChange(state.images)
        let now = deps.now()
        state.queue = unique.filter { stale(cached[$0], now: now) }
        let n = max(1, min(deps.concurrency, state.queue.count))
        await runEach(Array(0..<n)) { _, _ in
            while !state.queue.isEmpty {
                let key = state.queue.removeFirst()
                if isCancelled() { return }
                let url: String?
                do { url = try await deps.fetch(key) } catch { continue }
                try? await deps.library.saveRemoteImage(kind, key, url)
                state.images[key] = .some(url)
                if !isCancelled() { onChange(state.images) }
            }
        }
    }
}
