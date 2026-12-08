import Foundation

/// Changes waiting to be sent, persisted in `queue.json` so they survive restarts.
public actor SyncQueue {
    private struct State: Codable {
        var pending: [PendingChange] = []
        var failed: [FailedChange] = []
    }

    private let store: JSONFileStore
    private var state: State

    public init(store: JSONFileStore) {
        self.store = store
        self.state = (try? store.read(State.self, name: "queue")) ?? State()
    }

    public func enqueue(_ change: PendingChange) {
        state.pending.append(change)
        save()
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
        try? store.write(state, name: "queue")
    }
}
