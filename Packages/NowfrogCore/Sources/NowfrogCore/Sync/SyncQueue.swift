import Foundation

public enum StoreHealth: Equatable, Sendable {
    case ok
    /// The file was damaged; it was moved aside and the queue started empty. Shown in Settings.
    case recoveredFromCorruption
    /// The file could not be read (e.g. device locked). Nothing is written, so it is never overwritten.
    case unreadable
}

public enum SyncQueueError: Error, Equatable {
    case unreadable
}

/// Changes waiting to be sent, persisted in `queue.json` so they survive restarts.
public actor SyncQueue {
    private struct State: Codable {
        var pending: [PendingChange] = []
        var failed: [FailedChange] = []
    }

    private let store: JSONFileStore
    private var state: State

    public private(set) var health: StoreHealth

    public init(store: JSONFileStore) {
        self.store = store
        do {
            self.state = try store.read(State.self, name: "queue") ?? State()
            self.health = .ok
        } catch is JSONFileError {
            self.state = State()
            self.health = .recoveredFromCorruption
        } catch {
            self.state = State()
            self.health = .unreadable
        }
    }

    /// Throws when the queue cannot be saved, so the caller knows the change is not safe yet.
    public func enqueue(_ change: PendingChange) throws {
        guard health != .unreadable else { throw SyncQueueError.unreadable }
        state.pending.append(change)
        do {
            try store.write(state, name: "queue")
        } catch {
            state.pending.removeLast()
            throw error
        }
    }

    public func pending(for service: ServiceID) -> [PendingChange] {
        state.pending.filter { $0.service == service }
    }

    public func pendingCount(for service: ServiceID) -> Int { pending(for: service).count }

    public func remove(_ id: UUID) {
        state.pending.removeAll { $0.id == id }
        save()
    }

    public func bumpAttempts(_ id: UUID) {
        guard let i = state.pending.firstIndex(where: { $0.id == id }) else { return }
        state.pending[i].attempts += 1
        save()
    }

    public func markFailed(_ id: UUID, reason: String, at date: Date) {
        guard let i = state.pending.firstIndex(where: { $0.id == id }) else { return }
        let change = state.pending.remove(at: i)
        state.failed.append(FailedChange(change: change, reason: reason, failedAt: date))
        save()
    }

    public func failed() -> [FailedChange] { state.failed }

    public func retryFailed(_ id: UUID) {
        guard let i = state.failed.firstIndex(where: { $0.change.id == id }) else { return }
        var change = state.failed.remove(at: i).change
        change.attempts = 0
        state.pending.append(change)
        save()
    }

    public func discardFailed(_ id: UUID) {
        state.failed.removeAll { $0.change.id == id }
        save()
    }

    private func save() {
        guard health != .unreadable else { return }
        try? store.write(state, name: "queue")
    }
}
