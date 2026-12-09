import SwiftUI
import NowfrogCore

@MainActor @Observable
final class SubscriptionsModel {
    private(set) var subscriptions: [SubscriptionItem] = []
    /// Euros per unit, from `Subscriptions/rates.json` until Finance brings daily ECB rates.
    private(set) var rates: [String: Decimal] = [:]
    /// Euros per unit from Finance's daily ECB rates; `rates.json` wins for the currencies it lists.
    var financeRates: [String: Decimal] = [:]
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    let calendar = Calendar.autoupdatingCurrent

    @ObservationIgnored let store: SubscriptionStore
    @ObservationIgnored private var started = false
    @ObservationIgnored private var notificationTask: Task<Void, Never>?

    init(store: SubscriptionStore) {
        self.store = store
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            _ = try? await store.refresh()
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.subscriptions = snapshot
                self.rates = await store.rates()
                self.scheduleNotifications()
            }
        }
    }

    /// Logs renewals that passed while the app was closed and moves their dates on.
    func refresh() {
        run { _ = try await $0.refresh() }
    }

    func scheduleNotifications() {
        let plan = SubscriptionMath.notificationPlan(subscriptions, now: Date(), calendar: calendar)
        let previous = notificationTask
        notificationTask = Task {
            await previous?.value
            await LocalNotifications.apply(plan, prefix: "subscription.")
        }
    }

    // MARK: Queries

    var totals: CostTotals {
        SubscriptionMath.totals(subscriptions, eurPerUnit: financeRates.merging(rates) { _, manual in manual })
    }

    func upcoming(days: Int = 30) -> [UpcomingRenewal] {
        SubscriptionMath.upcoming(subscriptions, days: days, today: Date(), calendar: calendar)
    }

    var active: [SubscriptionItem] {
        subscriptions.filter(\.active).sorted { ($0.nextRenewal, $0.name) < ($1.nextRenewal, $1.name) }
    }

    var paused: [SubscriptionItem] {
        subscriptions.filter { !$0.active }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Actions

    func save(_ s: SubscriptionItem, isNew: Bool) {
        run { store in
            if isNew {
                _ = try await store.add(s)
            } else {
                try await store.update(s)
            }
        }
    }

    func setActive(_ s: SubscriptionItem, _ active: Bool) {
        var copy = s
        copy.active = active
        run { [copy] store in try await store.update(copy) }
    }

    func delete(_ s: SubscriptionItem) {
        let id = s.id
        run { try await $0.delete(id) }
    }

    private func run(_ work: @escaping @Sendable (SubscriptionStore) async throws -> Void) {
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

extension Decimal {
    /// "€12.99" / "US$10.50" in the user's locale.
    func money(_ currency: String) -> String {
        formatted(.currency(code: currency))
    }
}
