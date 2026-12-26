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

    /// How one sync ended, for a progress bar's last line.
    public enum Outcome: Equatable, Sendable {
        /// Sent `sent` changes, set `setAside` aside (Settings › Connections), refreshed the copy.
        case synced(sent: Int, setAside: Int)
        /// Stopped; the message is meant for the user.
        case failed(String)
        /// Did nothing: another sync of the service is running, or there is no adapter.
        case skipped
        /// Interrupted (screen closed, refresh cancelled): nothing lost, the next sync goes on.
        case cancelled
    }

    /// Sends the queued changes, then refreshes the copy.
    public func sync(_ id: ServiceID) async {
        _ = await sync(id, progress: nil)
    }

    /// The same for a progress bar: `progress` hears each stage ("Sending changes… i/n", then the adapter's download
    /// stages) and the outcome comes back.
    public func sync(_ id: ServiceID, progress: ProgressHandler?) async -> Outcome {
        // Claim the service before the first await: actors interleave at suspension points.
        guard let adapter = adapters[id], inFlight.insert(id).inserted else { return .skipped }
        defer { inFlight.remove(id) }
        // Nothing to do until the user logs in again (login clears the state).
        if await monitor.status(id).state == .loginExpired { return .failed(Self.readable(.unauthorized)) }

        let changes = await queue.pending(for: id)
        var sent = 0, setAside = 0
        for (index, change) in changes.enumerated() {
            await progress?(.running("Sending changes", done: index, total: changes.count))
            do {
                try await adapter.push(change)
                await queue.remove(change.id)
                sent += 1
            } catch let error as APIError {
                switch error {
                case .rejected(_, let message):
                    await queue.markFailed(change.id, reason: message, at: now())
                    setAside += 1
                    continue
                case .unauthorized, .offline:
                    await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
                    return .failed(Self.readable(error))
                case .server, .decoding:
                    if change.attempts + 1 >= Self.maxAttempts {
                        await queue.markFailed(change.id, reason: Self.reason(error), at: now())
                        setAside += 1
                        continue
                    }
                    await queue.bumpAttempts(change.id)
                    await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
                    return .failed(Self.readable(error))
                }
            } catch is CancellationError {
                // Interrupted (screen closed, refresh cancelled): not a failure, the change stays queued.
                return .cancelled
            } catch {
                // Not a network answer: the change itself cannot be sent (e.g. bad payload).
                await queue.markFailed(change.id, reason: String(describing: error), at: now())
                setAside += 1
                continue
            }
        }
        if !changes.isEmpty { await progress?(.running("Sending changes", done: changes.count, total: changes.count)) }
        do {
            try await adapter.pull(progress: progress)
            await monitor.recordSuccess(id, at: now(), pending: await queue.pendingCount(for: id), warning: await adapter.warning())
            return .synced(sent: sent, setAside: setAside)
        } catch let error as APIError {
            await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
            return .failed(Self.readable(error))
        } catch is CancellationError {
            // Interrupted: the next sync pulls again.
            return .cancelled
        } catch {
            await monitor.recordFailure(id, error: .decoding(String(describing: error)), pending: await queue.pendingCount(for: id))
            return .failed(Self.readable(.decoding(String(describing: error))))
        }
    }

    /// An error as a sentence for the person looking at the bar.
    public static func readable(_ error: APIError) -> String {
        switch error {
        case .unauthorized: return "The login expired: log in again to sync."
        case .offline: return "No connection. Changes stay queued and go out at the next sync."
        case .server(let status): return "The server had a problem (error \(status)). Try again in a while."
        case .rejected(let status, let message):
            return message.isEmpty ? "The server refused the request (error \(status))." : "The server refused: \(message)"
        case .decoding: return "The server's answer couldn't be read. Try again later."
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
