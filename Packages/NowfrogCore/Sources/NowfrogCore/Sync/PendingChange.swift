import Foundation

/// A change made on the phone that the service has not received yet.
public struct PendingChange: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let service: ServiceID
    /// Adapter-defined, e.g. "game.update", "episode.watched".
    public let kind: String
    /// Adapter-defined JSON.
    public let payload: Data
    public let createdAt: Date
    public var attempts: Int

    public init(id: UUID = UUID(), service: ServiceID, kind: String, payload: Data, createdAt: Date, attempts: Int = 0) {
        self.id = id
        self.service = service
        self.kind = kind
        self.payload = payload
        self.createdAt = createdAt
        self.attempts = attempts
    }
}

/// A change the server refused for good; kept so it can be inspected and retried from Settings.
public struct FailedChange: Codable, Equatable, Sendable {
    public let change: PendingChange
    public let reason: String
    public let failedAt: Date
}

/// One service's bridge between the queue and its backend.
public protocol ServiceAdapter: Sendable {
    var service: ServiceID { get }
    /// Sends one change; throws `APIError`.
    func push(_ change: PendingChange) async throws
    /// Refreshes the local mirror from the server; throws `APIError`.
    func pull() async throws
    /// The same, reporting its stages (and counts where it can measure them) for a progress bar.
    func pull(progress: ProgressHandler?) async throws
    /// After a successful pull: something the user should know although the server answered (BufferBuddy: a Buffer
    /// channel needs attention). Shown next to a green status; nil = nothing to say.
    func warning() async -> String?
}

extension ServiceAdapter {
    public func warning() async -> String? { nil }

    /// Adapters that can't say more than "downloading" get one indeterminate stage.
    public func pull(progress: ProgressHandler?) async throws {
        await progress?(.running("Downloading"))
        try await pull()
    }
}
