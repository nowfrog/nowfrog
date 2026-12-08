import Foundation

/// `loadFromStream` of `SF/src/core/player/controller.ts`: one more try with a fresh URL — at once after a 403
/// (expired or refused URL, e.g. the network changed), after 1.5 s for a download that died without a status.
/// Stops with CancellationError as soon as the track is no longer needed.
public enum StreamRetry {
    public static let networkRetryDelay: Double = 1.5

    public static func load(_ id: String,
                            resolve: @Sendable (String) async throws -> StreamInfo,
                            invalidate: @Sendable (String) async -> Void,
                            sleep: @Sendable (Double) async -> Void,
                            isNeeded: @Sendable () async -> Bool,
                            load: @Sendable (StreamInfo) async throws -> Void) async throws {
        let info = try await resolve(id)
        guard await isNeeded() else { throw CancellationError() }
        do {
            try await load(info)
        } catch {
            let refused = (error as? RangeDownloadError) == .status(403)
            let dropped = (error as? URLError).map { $0.code != .cancelled } ?? false
            guard refused || dropped else { throw error }
            if dropped {
                await sleep(networkRetryDelay)
                guard await isNeeded() else { throw CancellationError() }
            }
            await invalidate(id)
            let fresh = try await resolve(id)
            guard await isNeeded() else { throw CancellationError() }
            try await load(fresh)
        }
    }
}
