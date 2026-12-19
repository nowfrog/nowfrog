import Foundation

/// Sends queued changes to each service, then refreshes its mirror, and reports the result to the monitor.
public actor SyncEngine {
    private let queue: SyncQueue
    private let monitor: ConnectionMonitor
    private let adapters: [ServiceID: ServiceAdapter]
    private let now: @Sendable () -> Date

    public init(queue: SyncQueue, monitor: ConnectionMonitor, adapters: [ServiceAdapter], now: @escaping @Sendable () -> Date) {
        self.queue = queue
        self.monitor = monitor
        self.adapters = Dictionary(adapters.map { ($0.service, $0) }, uniquingKeysWith: { a, _ in a })
        self.now = now
    }

    public var services: [ServiceID] { ServiceID.allCases.filter { adapters[$0] != nil } }

    public func syncAll() async {
        for id in services { await sync(id) }
    }

    /// After this many server/decoding failures a change is set aside so it stops blocking the others.
    public static let maxAttempts = 5

    private var inFlight: Set<ServiceID> = []

    public func sync(_ id: ServiceID) async {
        // Claim the service before the first await: actors interleave at suspension points.
        guard let adapter = adapters[id], inFlight.insert(id).inserted else { return }
        defer { inFlight.remove(id) }
        // Nothing to do until the user logs in again (login clears the state).
        if await monitor.status(id).state == .loginExpired { return }

        for change in await queue.pending(for: id) {
            do {
                try await adapter.push(change)
                await queue.remove(change.id)
            } catch let error as APIError {
                switch error {
                case .rejected(_, let message):
                    await queue.markFailed(change.id, reason: message, at: now())
                    continue
                case .unauthorized, .offline:
                    await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
                    return
                case .server, .decoding:
                    if change.attempts + 1 >= Self.maxAttempts {
                        await queue.markFailed(change.id, reason: Self.reason(error), at: now())
                        continue
                    }
                    await queue.bumpAttempts(change.id)
                    await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
                    return
                }
            } catch is CancellationError {
                // Interrupted (screen closed, refresh cancelled): not a failure, the change stays queued.
                return
            } catch {
                // Not a network answer: the change itself cannot be sent (e.g. bad payload).
                await queue.markFailed(change.id, reason: String(describing: error), at: now())
                continue
            }
        }
        do {
            try await adapter.pull()
            await monitor.recordSuccess(id, at: now(), pending: await queue.pendingCount(for: id), warning: await adapter.warning())
        } catch let error as APIError {
            await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
        } catch is CancellationError {
            // Interrupted: the next sync pulls again.
        } catch {
            await monitor.recordFailure(id, error: .decoding(String(describing: error)), pending: await queue.pendingCount(for: id))
        }
    }

    /// A sync that starts after this call: one already running is waited for (at most `patience` seconds), since it may
    /// have read the server before the caller's news was there.
    public func syncAfresh(_ id: ServiceID, patience: TimeInterval = 20) async {
        let start = Date()
        while inFlight.contains(id), Date().timeIntervalSince(start) < patience {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
        await sync(id)
    }

    static func reason(_ error: APIError) -> String {
        switch error {
        case .server(let status): return "Server error \(status) after \(maxAttempts) tries"
        case .decoding(let message): return "Unexpected answer after \(maxAttempts) tries: \(message)"
        default: return "\(error)"
        }
    }
}
