import Foundation

public enum ConnectionState: Codable, Equatable, Sendable {
    case neverSynced
    case synced
    case pending(Int)
    case loginExpired
    case offline
    case error(String)
}

public struct ConnectionStatus: Codable, Equatable, Sendable {
    public var state: ConnectionState
    public var lastSync: Date?
    public var lastError: String?

    public init(state: ConnectionState = .neverSynced, lastSync: Date? = nil, lastError: String? = nil) {
        self.state = state
        self.lastSync = lastSync
        self.lastError = lastError
    }
}

/// The live status of every connection, shown in Settings › Connections. Persisted in `connections.json`.
public actor ConnectionMonitor {
    private let store: JSONFileStore
    private var statuses: [ServiceID: ConnectionStatus]
    private var continuations: [UUID: AsyncStream<[ServiceID: ConnectionStatus]>.Continuation] = [:]

    public init(store: JSONFileStore) {
        self.store = store
        self.statuses = (try? store.read([ServiceID: ConnectionStatus].self, name: "connections")) ?? [:]
    }

    public func status(_ id: ServiceID) -> ConnectionStatus { statuses[id] ?? ConnectionStatus() }

    public func all() -> [ServiceID: ConnectionStatus] {
        Dictionary(uniqueKeysWithValues: ServiceID.allCases.map { ($0, status($0)) })
    }

    public func recordSuccess(_ id: ServiceID, at date: Date, pending: Int) {
        var s = status(id)
        s.state = pending > 0 ? .pending(pending) : .synced
        s.lastSync = date
        s.lastError = nil
        update(id, s)
    }

    public func recordFailure(_ id: ServiceID, error: APIError, pending: Int) {
        var s = status(id)
        switch error {
        case .unauthorized:
            s.state = .loginExpired
            s.lastError = "Login expired"
        case .offline:
            s.state = .offline
        case .server(let code):
            s.state = .error("Server error \(code)")
            s.lastError = "Server error \(code)"
        case .rejected(let code, let message):
            s.state = .error("Rejected \(code): \(message)")
            s.lastError = "Rejected \(code): \(message)"
        case .decoding(let message):
            s.state = .error("Unexpected answer")
            s.lastError = "Unexpected answer: \(message)"
        }
        update(id, s)
    }

    /// Emits the full snapshot now and after every change.
    public func updates() -> AsyncStream<[ServiceID: ConnectionStatus]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<[ServiceID: ConnectionStatus]>.makeStream()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        continuation.yield(all())
        return stream
    }

    private func removeContinuation(_ id: UUID) { continuations[id] = nil }

    private func update(_ id: ServiceID, _ s: ConnectionStatus) {
        statuses[id] = s
        try? store.write(statuses, name: "connections")
        let snapshot = all()
        for c in continuations.values { c.yield(snapshot) }
    }
}
