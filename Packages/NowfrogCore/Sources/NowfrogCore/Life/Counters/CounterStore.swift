import Foundation

/// The Counters section: one `<id>.json` per counter in `Documents/Counters/`. The files are the truth;
/// this actor reads them once, then writes each change back atomically.
public actor CounterStore {
    public let directory: URL
    public let activity: ActivityLog
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var counters: [UUID: Counter] = [:]
    /// The file each counter was read from (hand-made files keep their name).
    private var files: [UUID: URL] = [:]
    private var loaded = false
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    private var listeners = Broadcaster<[Counter]>()

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.calendar = calendar
    }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        var found: [UUID: Counter] = [:]
        var foundFiles: [UUID: URL] = [:]
        var skipped: [SkippedFile] = []
        let decoder = JSONFileStore.makeDecoder()
        for url in SectionFiles.jsonFiles(in: directory) {
            do {
                let c = try decoder.decode(Counter.self, from: Data(contentsOf: url))
                if found[c.id] != nil {
                    skipped.append(SkippedFile(name: url.lastPathComponent, reason: "Same id as \(foundFiles[c.id]!.lastPathComponent)"))
                    continue
                }
                found[c.id] = c
                foundFiles[c.id] = url
            } catch {
                skipped.append(SkippedFile(name: url.lastPathComponent, reason: SectionFiles.describe(error)))
            }
        }
        counters = found
        files = foundFiles
        loaded = true
        lastReport = LoadReport(loaded: found.count, skipped: skipped)
        listeners.send(sorted())
        return lastReport
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    private func sorted() -> [Counter] {
        counters.values.sorted {
            ($0.createdAt, $0.name, $0.id.uuidString) < ($1.createdAt, $1.name, $1.id.uuidString)
        }
    }

    public func all() -> [Counter] {
        ensureLoaded()
        return sorted()
    }

    public func counter(_ id: UUID) -> Counter? {
        ensureLoaded()
        return counters[id]
    }

    /// The current list now and after every change.
    public func changes() -> AsyncStream<[Counter]> {
        ensureLoaded()
        return listeners.subscribe(initial: sorted())
    }

    // MARK: Changing

    /// `id`: a counter Claude created (its id comes from the Worker); refused when already in use.
    public func create(name: String, symbol: String, colorHex: String, dailyGoal: Int?, id: UUID? = nil) throws -> Counter {
        ensureLoaded()
        if let id, counters[id] != nil { throw LifeStoreError.invalid("That counter already exists.") }
        let c = Counter(id: id ?? UUID(), name: try Self.cleanName(name), symbol: symbol, colorHex: colorHex, createdAt: now(),
                        dailyGoal: Self.cleanGoal(dailyGoal))
        try save(c)
        return c
    }

    /// Adds `delta` (1 for a tap, any non-zero amount for a custom entry) now, or at `at` (a tap made in a widget
    /// earlier, applied when the app next runs).
    @discardableResult
    public func add(_ delta: Int = 1, to id: UUID, at time: Date? = nil) throws -> Counter {
        guard delta != 0 else { throw LifeStoreError.invalid("Enter an amount other than zero.") }
        var c = try existing(id)
        let at = time ?? now()
        c.events.append(CounterEvent(at: at, delta: delta))
        try save(c)
        try? activity.append(ActivityEvent(section: .counters, kind: .counted, itemId: id.uuidString, title: c.name,
                                           at: at, value: Decimal(delta)))
        return c
    }

    /// Removes today's last entry. Returns false when there is nothing to undo today.
    @discardableResult
    public func undoLast(_ id: UUID) throws -> Bool {
        var c = try existing(id)
        let at = now()
        let today = calendar.startOfDay(for: at)
        guard let index = c.events.indices.last(where: { calendar.startOfDay(for: c.events[$0].at) == today }) else { return false }
        let removed = c.events.remove(at: index)
        try save(c)
        // Recorded as the opposite change so the log still adds up.
        let undo = removed.delta == .min ? Int.max : -removed.delta
        try? activity.append(ActivityEvent(section: .counters, kind: .counted, itemId: id.uuidString, title: c.name,
                                           at: at, value: Decimal(undo)))
        return true
    }

    public func edit(_ id: UUID, name: String, symbol: String, colorHex: String, dailyGoal: Int?) throws {
        var c = try existing(id)
        c.name = try Self.cleanName(name)
        c.symbol = symbol
        c.colorHex = colorHex
        c.dailyGoal = Self.cleanGoal(dailyGoal)
        try save(c)
    }

    public func setArchived(_ id: UUID, _ archived: Bool) throws {
        var c = try existing(id)
        c.archived = archived
        try save(c)
    }

    /// Moves the counter's file to `Counters/.trash/`.
    public func delete(_ id: UUID) throws {
        _ = try existing(id)
        let url = files[id] ?? fileURL(id)
        try SectionFiles.moveToTrash(url, directory: directory)
        counters[id] = nil
        files[id] = nil
        listeners.send(sorted())
    }

    // MARK: Helpers

    private func existing(_ id: UUID) throws -> Counter {
        ensureLoaded()
        guard let c = counters[id] else { throw LifeStoreError.notFound }
        return c
    }

    private func fileURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    private func save(_ c: Counter) throws {
        let url = files[c.id] ?? fileURL(c.id)
        try SectionFiles.write(c, to: url)
        counters[c.id] = c
        files[c.id] = url
        listeners.send(sorted())
    }

    static func cleanName(_ name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw LifeStoreError.invalid("Give it a name.") }
        return n
    }

    static func cleanGoal(_ goal: Int?) -> Int? {
        guard let goal, goal > 0 else { return nil }
        return goal
    }
}
