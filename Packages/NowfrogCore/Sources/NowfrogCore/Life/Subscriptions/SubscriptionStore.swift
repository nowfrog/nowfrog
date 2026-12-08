import Foundation

/// The Subscriptions section: `Documents/Subscriptions/subscriptions.json`, plus an optional `rates.json`
/// (`{ "USD": 0.92 }`, euros per unit) until Finance provides daily rates.
public actor SubscriptionStore {
    public let directory: URL
    public let activity: ActivityLog
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var items: [SubscriptionItem] = []
    private var loaded = false
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    private var listeners = Broadcaster<[SubscriptionItem]>()

    static let fileName = "subscriptions"

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.calendar = calendar
    }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        var skipped: [SkippedFile] = []
        var found: [SubscriptionItem] = []
        do {
            found = try JSONFileStore(directory: directory).read(SubscriptionsFile.self, name: Self.fileName)?.subscriptions ?? []
        } catch JSONFileError.corrupt(let movedTo) {
            skipped.append(SkippedFile(name: "\(Self.fileName).json", reason: "Unreadable, moved to \(movedTo.lastPathComponent)"))
        } catch {
            skipped.append(SkippedFile(name: "\(Self.fileName).json", reason: SectionFiles.describe(error)))
        }
        var seen = Set<UUID>()
        items = found.filter { seen.insert($0.id).inserted }
        loaded = true
        lastReport = LoadReport(loaded: items.count, skipped: skipped)
        listeners.send(items)
        return lastReport
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    public func all() -> [SubscriptionItem] {
        ensureLoaded()
        return items
    }

    public func changes() -> AsyncStream<[SubscriptionItem]> {
        ensureLoaded()
        return listeners.subscribe(initial: items)
    }

    /// Euros per unit of each currency, from `rates.json` (keys upper-cased). Empty when missing or unreadable.
    public func rates() -> [String: Decimal] {
        let url = directory.appendingPathComponent("rates.json")
        guard let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: Decimal].self, from: data) else { return [:] }
        return Dictionary(table.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Changing

    /// Adds a subscription. A start date in the past begins from its next renewal (earlier payments are not logged).
    public func add(_ draft: SubscriptionItem) throws -> SubscriptionItem {
        ensureLoaded()
        var s = try normalized(draft)
        if items.contains(where: { $0.id == s.id }) { s.id = UUID() }
        items.append(s)
        try save()
        try refresh()
        return items.first { $0.id == s.id } ?? s
    }

    public func update(_ subscription: SubscriptionItem) throws {
        ensureLoaded()
        guard let i = items.firstIndex(where: { $0.id == subscription.id }) else { throw LifeStoreError.notFound }
        items[i] = try normalized(subscription)
        try save()
        try refresh()
    }

    public func delete(_ id: UUID) throws {
        ensureLoaded()
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw LifeStoreError.notFound }
        items.remove(at: i)
        try save()
    }

    /// Moves every renewal date past today, logging each passed renewal as money spent. Call on launch and when
    /// the app comes back to the foreground.
    @discardableResult
    public func refresh() throws -> [ActivityEvent] {
        ensureLoaded()
        let today = now()
        var events: [ActivityEvent] = []
        var changed = false
        for i in items.indices {
            let (moved, passed) = SubscriptionMath.advance(items[i], today: today, calendar: calendar)
            guard !passed.isEmpty else { continue }
            changed = true
            items[i] = moved
            events += passed.map {
                ActivityEvent(section: .subscriptions, kind: .spent, itemId: moved.id.uuidString, title: moved.name,
                              at: $0, value: moved.amount)
            }
        }
        if changed {
            try save()
            try? activity.append(events)
        }
        return events
    }

    // MARK: Helpers

    private func normalized(_ draft: SubscriptionItem) throws -> SubscriptionItem {
        var s = draft
        s.name = s.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.name.isEmpty else { throw LifeStoreError.invalid("Give the subscription a name.") }
        guard s.amount >= 0 else { throw LifeStoreError.invalid("The amount can't be negative.") }
        s.currency = s.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard s.currency.count == 3, s.currency.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }) else {
            throw LifeStoreError.invalid("Use a three-letter currency code, like EUR or USD.")
        }
        if case .everyNMonths(let n) = s.cycle { s.cycle = .everyNMonths(min(max(n, 1), 1200)) }
        s.remindDaysBefore = min(s.remindDaysBefore, 365)
        let today = calendar.startOfDay(for: now())
        if calendar.startOfDay(for: s.nextRenewal) < today {
            s.nextRenewal = SubscriptionMath.firstRenewal(start: s.startDate, cycle: s.cycle, onOrAfter: today, calendar: calendar)
                ?? s.nextRenewal
        }
        return s
    }

    private func save() throws {
        try SectionFiles.write(SubscriptionsFile(subscriptions: items), to: directory.appendingPathComponent("\(Self.fileName).json"))
        listeners.send(items)
    }
}
