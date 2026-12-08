import SwiftUI
import NowfrogCore

/// Counters as the screens see them: a copy of the store's list, refreshed on every change.
@MainActor @Observable
final class CountersModel {
    private(set) var counters: [Counter] = []
    var errorMessage: String?
    /// For `.alert(isPresented:)`.
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    let calendar = Calendar.autoupdatingCurrent

    @ObservationIgnored let store: CounterStore
    @ObservationIgnored private var started = false
    @ObservationIgnored private var knownNames: [String] = []

    init(store: CounterStore) {
        self.store = store
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.counters = snapshot
                let names = snapshot.filter { !$0.archived }.map(\.name)
                if names != self.knownNames {
                    self.knownNames = names
                    // Siri and Shortcuts learn the counters' names for "Add one to … in nowfrog".
                    NowfrogShortcuts.updateAppShortcutParameters()
                }
            }
        }
    }

    func counter(_ id: UUID) -> Counter? { counters.first { $0.id == id } }

    func today(_ c: Counter) -> Int { CounterStats.today(c.events, now: Date(), calendar: calendar) }

    func summary(_ c: Counter) -> CounterSummary { CounterStats.summary(c, now: Date(), calendar: calendar) }

    // MARK: Actions

    func add(_ delta: Int = 1, to c: Counter) {
        let id = c.id
        run { _ = try await $0.add(delta, to: id) }
    }

    func undoLast(_ c: Counter) {
        let id = c.id
        run { _ = try await $0.undoLast(id) }
    }

    func create(name: String, symbol: String, colorHex: String, dailyGoal: Int?) {
        run { _ = try await $0.create(name: name, symbol: symbol, colorHex: colorHex, dailyGoal: dailyGoal) }
    }

    func edit(_ c: Counter, name: String, symbol: String, colorHex: String, dailyGoal: Int?) {
        let id = c.id
        run { try await $0.edit(id, name: name, symbol: symbol, colorHex: colorHex, dailyGoal: dailyGoal) }
    }

    func setArchived(_ c: Counter, _ archived: Bool) {
        let id = c.id
        run { try await $0.setArchived(id, archived) }
    }

    func delete(_ c: Counter) {
        let id = c.id
        run { try await $0.delete(id) }
    }

    private func run(_ work: @escaping @Sendable (CounterStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }
}
