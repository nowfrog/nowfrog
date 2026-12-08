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

    public func sync(_ id: ServiceID) async {
        guard let adapter = adapters[id] else { return }
        for change in await queue.pending(for: id) {
            do {
                try await adapter.push(change)
                await queue.remove(change.id)
            } catch let error as APIError {
                if case .rejected(_, let message) = error {
                    await queue.markFailed(change.id, reason: message, at: now())
                    continue
                }
                await queue.bumpAttempts(change.id)
                await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
                return
            } catch {
                await queue.bumpAttempts(change.id)
                await monitor.recordFailure(id, error: .decoding(String(describing: error)), pending: await queue.pendingCount(for: id))
                return
            }
        }
        do {
            try await adapter.pull()
            await monitor.recordSuccess(id, at: now(), pending: await queue.pendingCount(for: id))
        } catch let error as APIError {
            await monitor.recordFailure(id, error: error, pending: await queue.pendingCount(for: id))
        } catch {
            await monitor.recordFailure(id, error: .decoding(String(describing: error)), pending: await queue.pendingCount(for: id))
        }
    }
}
