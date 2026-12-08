import Foundation

/// In-memory cache of audio URLs (`SF/src/core/player/streamCache.ts`): reused while more than 10 minutes remain,
/// concurrent requests share one fetch, errors are not cached, `invalidate` during a fetch keeps the result out.
public actor StreamCache {
    public typealias Source = @Sendable (String) async throws -> StreamInfo
    static let reuseMargin: TimeInterval = 10 * 60

    private let source: Source
    private let now: @Sendable () -> Date
    private var ready: [String: StreamInfo] = [:]
    private var inflight: [String: (id: UUID, task: Task<StreamInfo, Error>)] = [:]

    public init(source: @escaping Source, now: @escaping @Sendable () -> Date = { Date() }) { self.source = source; self.now = now }

    public func get(_ trackId: String) async throws -> StreamInfo {
        if let c = ready[trackId], c.expiresAt.timeIntervalSince(now()) > Self.reuseMargin { return c }
        if let f = inflight[trackId] { return try await f.task.value }
        let id = UUID()
        let source = self.source
        let task = Task { try await source(trackId) }
        inflight[trackId] = (id, task)
        do {
            let info = try await task.value
            if inflight[trackId]?.id == id { ready[trackId] = info; inflight[trackId] = nil }
            return info
        } catch {
            if inflight[trackId]?.id == id { inflight[trackId] = nil }
            throw error
        }
    }

    public func invalidate(_ trackId: String) { ready[trackId] = nil; inflight[trackId] = nil }
}
