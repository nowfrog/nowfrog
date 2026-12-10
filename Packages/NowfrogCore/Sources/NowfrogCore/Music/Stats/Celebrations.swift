import Foundation

// Celebrated milestones (SF `core/stats/celebrations.ts`): a milestone just reached (one of the kinds of
// `Milestones.catalog`) is marked "to celebrate" (`stats.milestonesPending`); at the next app opening the celebration
// runs and it moves to the "seen" ones (`stats.milestonesSeen`). At the first run (seen missing) and at the first check
// with a new catalogue (`milestones.catalog` below `Milestones.catalogVersion`) the milestones already reached become
// seen with no celebration nor notification. Pure logic: queries and settings come from outside.

/// One celebration: shown one after the other (one per kind), the kinds beyond the maximum counted in «e altri N».
public struct CelebrationPlan: Equatable, Sendable {
    public var shown: [Milestone]
    public var rest: [Milestone]
    public init(shown: [Milestone], rest: [Milestone]) { self.shown = shown; self.rest = rest }
}

/// Texts of a milestone's celebration: the big text, «e altri N» (nil when none) and the VoiceOver label (no emoji).
public struct CelebrationTexts: Equatable, Sendable {
    public var text: String
    public var more: String?
    public var label: String
    public init(text: String, more: String?, label: String) { self.text = text; self.more = more; self.label = label }
}

/// Colours of a kind's celebration: the 9 aurora colours (background) and the 9 confetti colours.
public struct CelebrationColorSet: Equatable, Sendable {
    public var aurora: [String]
    public var confetti: [String]
    public init(aurora: [String], confetti: [String]) { self.aurora = aurora; self.confetti = confetti }
}

/// A confetti particle: positions and times as fractions (0...1), sizes in points.
public struct ConfettiParticle: Equatable, Sendable {
    /// Horizontal start, fraction of the width.
    public var x: Double
    /// Start delay, fraction of the duration.
    public var delay: Double
    /// Fall duration, fraction of the duration (the particle leaves the bottom by the end).
    public var fall: Double
    /// Maximum horizontal sway, in points (signed).
    public var drift: Double
    /// Turns on itself while falling (signed).
    public var spin: Double
    public var width: Double
    public var height: Double
    /// Index in the colour palette.
    public var color: Int
}

public enum Celebrations {
    /// At most one milestone check every 10 s (after counted plays).
    public static let checkIntervalMs: Int64 = 10_000
    /// The heavy milestone count (artists, night, fan, explorer, album: milestoneCounts) is redone at most once every 5
    /// minutes; in between the checks use the one in memory. Totals and streak are cheap and read at every check.
    public static let heavyIntervalMs: Int64 = 5 * 60_000
    /// Milestones shown one after the other in a celebration (one per kind); the others go into «e altri N».
    public static let maxShown = 3
    /// A milestone's celebration closes by itself after this time (not with VoiceOver on).
    public static let autoCloseMs = 4000
    /// After a milestone appears taps are ignored for this time: a double tap does not skip the next one.
    public static let tapGuardMs = 450

    /// Stable key of a milestone: `hours:100`, `plays:1000`, `streak:7`, `album:1`.
    public static func milestoneKey(_ m: Milestone) -> String { m.key }

    /// The milestone of a key; nil if the kind does not exist or the value is not one of its steps. Keys saved with the
    /// earlier catalogue stay valid (their steps are all still there).
    public static func parseMilestoneKey(_ key: String) -> Milestone? {
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let name = parts[0], digits = parts[1]
        guard !name.isEmpty, name.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return nil }
        guard !digits.isEmpty, digits.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        guard let kind = MilestoneKind(rawValue: String(name)), let value = Int(digits) else { return nil }
        return Milestones.steps(kind).contains(value) ? Milestone(kind: kind, value: value) : nil
    }

    /// Importance of a milestone: the step reached in proportion to its scale (the shortest, days in a row, climbs faster:
    /// 7 days in a row are worth more than 10 hours). 0...1.
    public static func milestoneImportance(_ m: Milestone) -> Double {
        let steps = Milestones.steps(m.kind)
        let index = steps.firstIndex(of: m.value) ?? -1
        return Double(index + 1) / Double(steps.count)
    }

    private static func kindIndex(_ k: MilestoneKind) -> Int { MilestoneKind.allCases.firstIndex(of: k) ?? 0 }

    /// From the most to the least important; ties in catalogue kind order (hours, plays, streak, ...). As a sort
    /// predicate (`a` before `b`).
    public static func byImportance(_ a: Milestone, _ b: Milestone) -> Bool {
        let ia = milestoneImportance(a), ib = milestoneImportance(b)
        if ia != ib { return ia > ib }
        return kindIndex(a.kind) < kindIndex(b.kind)
    }

    /// The milestones reached not seen yet, from the most important.
    public static func newlyReached(_ reached: [Milestone], seen: Set<String>) -> [Milestone] {
        reached.filter { !seen.contains($0.key) }.sorted(by: byImportance)
    }

    /// First run (`stats.milestonesSeen` missing): every milestone already reached becomes seen, with no celebration nor
    /// notification. The same at a catalogue change, joined to the seen ones already there.
    public static func initialSeen(_ reached: [Milestone]) -> [String] { reached.map(\.key) }

    /// List of keys saved as JSON; nil if missing or unreadable (counts as missing).
    public static func parseKeyList(_ raw: String?) -> [String]? {
        guard let raw, let data = raw.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let array = value as? [Any] else { return nil }
        return array.compactMap { $0 as? String }
    }

    static func encodeKeys(_ keys: [String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: keys, options: [])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Milestones of a key list (unknown keys skipped), without duplicates, from the most important.
    public static func milestonesOf(_ keys: [String]) -> [Milestone] {
        var seen = Set<String>()
        var out: [Milestone] = []
        for key in keys {
            guard let m = parseMilestoneKey(key), !seen.contains(m.key) else { continue }
            seen.insert(m.key)
            out.append(m)
        }
        return out.sorted(by: byImportance)
    }

    /// A celebration: for every kind only the highest step (100 hours, not also 50 and 10), from the most important, at
    /// most `max`; the kinds beyond `max` are counted in «e altri N» on the last and become seen with it. «e altri N»
    /// counts only different kinds: lower steps of the same kind appear nowhere and become seen silently with their
    /// highest step (`celebrated` covers them).
    public static func celebrationPlan(_ pending: [Milestone], max: Int = maxShown) -> CelebrationPlan {
        var kinds = Set<MilestoneKind>()
        var heads: [Milestone] = []
        // in the same kind the highest step is also the most important: it comes first, the others are skipped
        for m in pending.sorted(by: byImportance) where !kinds.contains(m.kind) {
            kinds.insert(m.kind)
            heads.append(m)
        }
        let cut = Swift.min(Swift.max(0, max), heads.count)
        return CelebrationPlan(shown: Array(heads[..<cut]), rest: Array(heads[cut...]))
    }

    /// `m` is covered by one of `by`: same kind, higher or equal step.
    static func coveredBy(_ m: Milestone, _ by: [Milestone]) -> Bool {
        by.contains { $0.kind == m.kind && $0.value >= m.value }
    }

    /// Celebration texts of a milestone: the big text («50 ascolti del tuo artista preferito! ❤️»), «e altri N» if
    /// `more` > 0 and the VoiceOver label, joining them without emoji (otherwise it reads their names).
    public static func celebrationTexts(_ m: Milestone, more: Int, translator: SFTranslator) -> CelebrationTexts {
        let text = translator.t("stats.celebration.\(m.kind.rawValue)", ["count": .number(Double(m.value))])
        let moreText = more > 0 ? translator.t("stats.celebration.more", ["count": .number(Double(more))]) : nil
        let milestone = StatsText.withoutEmoji(moreText.map { "\(text) \($0)" } ?? text)
        return CelebrationTexts(text: text, more: moreText, label: translator.t("stats.celebration.a11y", ["milestone": .string(milestone)]))
    }

    /// App accent (#FF4D5E), also among the confetti.
    static let accent = "#FF4D5E"

    /// Two bright colours per milestone kind, from which the celebration aurora is born (like Wrapped's card colours)
    /// and the medal gradient on the board. The first three kinds keep their colours; the new ones have their own tint
    /// (distinct, mean ΔE >= 25) and carry white text and symbol (contrast >= 3:1).
    public static let colors: [MilestoneKind: [String]] = [
        .hours: ["#FF4D5E", "#7B2FF7"],
        .plays: ["#2FB8FF", "#7B2FF7"],
        .streak: ["#FFB13D", "#E83A5F"],
        // burnt orange towards raspberry
        .artists: ["#E8590C", "#B02A5B"],
        // light blue towards indigo
        .tracks: ["#1C7ED6", "#3B3FC4"],
        // bright pink, the heart of Favorites
        .likes: ["#E03E8C", "#A3195B"],
        // leaf green towards petrol green
        .playlists: ["#2B9348", "#126E58"],
        // indigo towards night blue
        .night: ["#4A3FB8", "#17134D"],
        // golden bronze, the fan's star
        .fan: ["#B7791F", "#8A3A12"],
        // dark turquoise towards ocean blue, the compass
        .explorer: ["#0E8C8C", "#0B5D7A"],
        // plum purple, the vinyl
        .album: ["#A33FC4", "#6A2A9C"],
    ]

    /// Celebration colours of a kind: the 9 aurora colours (auroraColors of the two bright colours) for the background
    /// and, for the confetti, the two bright colours, the accent and the 6 light aurora colours (not the bottom row).
    public static func celebrationColors(_ kind: MilestoneKind) -> CelebrationColorSet {
        let pair = colors[kind] ?? ["#FF4D5E", "#7B2FF7"]
        let aurora = Palette.auroraColors(pair.map(Palette.hexToRgb))
        return CelebrationColorSet(aurora: aurora, confetti: pair + [accent] + aurora.prefix(6))
    }

    /// `count` confetti particles for a palette of `colors` colours (deterministic from the seed).
    public static func confettiParticles(count: Int, colors: Int, seed: UInt32 = 1) -> [ConfettiParticle] {
        var rnd = Palette.Mulberry32(a: seed)
        func between(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * rnd.next() }
        return (0..<Swift.max(0, count)).map { i in
            let delay = between(0, 0.3)
            let strip = rnd.next() < 0.5
            // spread over the whole width, without holes: one per slice
            let x = (Double(i) + between(0.1, 0.9)) / Double(count)
            let fall = between(0.55, 1 - delay)
            let drift = between(-36, 36)
            let spin = between(-2.5, 2.5)
            let width = strip ? between(5, 7) : between(8, 11)
            let height = strip ? between(12, 16) : between(8, 11)
            return ConfettiParticle(x: x, delay: delay, fall: fall, drift: drift, spin: spin, width: width, height: height,
                                    color: i % Swift.max(1, colors))
        }
    }
}

// MARK: - tracker

/// Dependencies of the milestone tracker (SF `MilestoneTrackerDeps`).
public struct MilestoneTrackerDeps: Sendable {
    public var queries: any StatsQuerying
    public var settings: any StatsSettingsStore
    /// Favorites and playlists right now (two COUNTs).
    public var library: any CollectionCounting
    /// Local calendar (periods, All Time) and, without `offsetAt`, its time zone for days and local hours.
    public var calendar: Calendar
    public var offsetAt: StatsOffsetAt?
    /// Clock (ms) for the heavy count interval.
    public var clock: @Sendable () -> Int64
    /// Milestones just reached in a check, from the most important (one notification for all); not awaited, its errors
    /// do not count.
    public var onReached: (@Sendable ([Milestone]) async throws -> Void)?

    public init(queries: any StatsQuerying, settings: any StatsSettingsStore, library: any CollectionCounting,
                calendar: Calendar = .current, offsetAt: StatsOffsetAt? = nil,
                clock: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded()) },
                onReached: (@Sendable ([Milestone]) async throws -> Void)? = nil) {
        self.queries = queries; self.settings = settings; self.library = library; self.calendar = calendar
        self.offsetAt = offsetAt; self.clock = clock; self.onReached = onReached
    }
}

/// Milestone tracker (SF `createMilestoneTracker`). Reads and writes of the two keys run one after the other, in call
/// order: a check and a finished celebration never overlap. `checkTask`/`celebratedTask` enqueue synchronously.
public final class MilestoneTracker: @unchecked Sendable {
    public typealias Listener = @Sendable ([Milestone]) throws -> Void

    private struct Heavy { var counts: MilestoneCounts; var at: Int64; var plays: String }

    private let deps: MilestoneTrackerDeps
    private let offsets: StatsOffsetAt
    private let lock = NSLock()
    private var lastStamp: String?
    /// Last heavy count: when (clock) and with which plays (plays fingerprint).
    private var heavy: Heavy?
    private var listeners: [UUID: Listener] = [:]
    private var tail: Task<Void, Never>?

    public init(_ deps: MilestoneTrackerDeps) {
        self.deps = deps
        offsets = StatsTime.offsets(deps.offsetAt, deps.calendar)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Runs `op` after every operation enqueued before it.
    private func serial<T: Sendable>(_ op: @escaping @Sendable () async throws -> T) -> Task<T, Error> {
        locked {
            let previous = tail
            let task = Task<T, Error> {
                await previous?.value
                return try await op()
            }
            tail = Task { _ = try? await task.value }
            return task
        }
    }

    /// Computes the values of every kind, compares them with the seen and pending ones, saves the new ones as pending and
    /// returns them (most important first). At the first run, and at the first check with a new catalogue, marks the
    /// reached ones as seen and returns `[]` (pending ones stay at a catalogue change). With no new plays nor changed
    /// Favorites or playlists since the last check (same fingerprint) reads nothing else and returns `[]`, unless a
    /// heavy count of earlier plays has expired (`Celebrations.heavyIntervalMs`).
    public func check(now: Date = Date()) async throws -> [Milestone] { try await checkTask(now: now).value }

    /// `check`, enqueued synchronously.
    public func checkTask(now: Date = Date()) -> Task<[Milestone], Error> { serial { try await self.runCheck(now) } }

    /// The milestones to celebrate, from the most important.
    public func pending() async throws -> [Milestone] { try await serial { try await self.runPending() }.value }

    /// Milestones celebrated: they leave the pending ones and enter the seen ones.
    public func celebrated(_ ms: [Milestone]) async throws { try await celebratedTask(ms).value }

    /// `celebrated`, enqueued synchronously.
    public func celebratedTask(_ ms: [Milestone]) -> Task<Void, Error> { serial { try await self.runCelebrated(ms) } }

    /// Forgets the last check's fingerprint and the heavy count in memory (after a backup restore).
    public func invalidate() {
        locked {
            lastStamp = nil
            heavy = nil
        }
    }

    /// Notice at every check that finds new milestones (already saved as pending): the celebration starts at once, also
    /// with the app open. Returns the function that removes the subscription.
    public func subscribe(_ listener: @escaping Listener) -> @Sendable () -> Void {
        let id = UUID()
        locked { listeners[id] = listener }
        return { [weak self] in self?.removeListener(id) }
    }

    private func removeListener(_ id: UUID) { locked { listeners[id] = nil } }

    // MARK: operations

    private func readKeys(_ key: String) async throws -> [String]? {
        Celebrations.parseKeyList(try await deps.settings.setting(key))
    }

    private func writeKeys(_ key: String, _ keys: [String]) async throws {
        try await deps.settings.setSetting(key, Celebrations.encodeKeys(keys))
    }

    private func saveCatalogVersion() async throws {
        try await deps.settings.setSetting(StatsSettingKeys.milestonesCatalog, String(Milestones.catalogVersion))
    }

    private func currentHeavy() -> Heavy? { locked { heavy } }
    private func storeHeavy(_ h: Heavy) { locked { heavy = h } }

    /// The count in memory is valid: done with the same plays, or less than `heavyIntervalMs` ago.
    private func heavyValid(_ plays: String, _ nowMs: Int64) -> Bool {
        locked {
            guard let h = heavy else { return false }
            return h.plays == plays || nowMs - h.at < Celebrations.heavyIntervalMs
        }
    }

    private func runCheck(_ now: Date) async throws -> [Milestone] {
        async let stampResult = deps.queries.playsStamp()
        async let countsResult = deps.library.collectionCounts()
        let plays = (try await stampResult).stamp
        let counts = try await countsResult
        // Favorites and playlists in the fingerprint: they change without new plays
        let stamp = "\(plays)|\(counts.likes)|\(counts.playlists)"
        let nowMs = deps.clock()
        let stale = locked { heavy.map { $0.plays != plays } ?? false }
        let last = locked { lastStamp }
        // same fingerprint: nothing new, unless the last check used a heavy count of earlier plays that has now expired
        // (a heavy milestone reached recently shows at the first check after)
        if stamp == last && !(stale && !heavyValid(plays, nowMs)) { return [] }
        let sources = HeavyCountQueries(inner: deps.queries) { [self] segs in
            if self.heavyValid(plays, nowMs), let h = self.currentHeavy() { return h.counts }
            let fresh = try await self.deps.queries.milestoneCounts(segs)
            self.storeHeavy(Heavy(counts: fresh, at: nowMs, plays: plays))
            return fresh
        }
        let stats = try await Milestones.loadMilestoneStats(sources, library: counts, now: now, calendar: deps.calendar, offsetAt: offsets)
        let reached = Milestones.milestonesFrom(stats).reached
        let reachedMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        guard let seen = try await readKeys(StatsSettingKeys.milestonesSeen) else {
            try await writeKeys(StatsSettingKeys.milestonesSeen, Celebrations.initialSeen(reached))
            try await saveCatalogVersion()
            try await recordDates(reached: reached, fresh: [], nowMs: reachedMs)
            locked { lastStamp = stamp }
            return []
        }
        // JS `Number(raw)`: missing or unreadable = NaN, which is not >= the version
        let version = Double(try await deps.settings.setting(StatsSettingKeys.milestonesCatalog) ?? "") ?? .nan
        let pending = try await readKeys(StatsSettingKeys.milestonesPending) ?? []
        if !(version >= Double(Milestones.catalogVersion)) {
            try await upgradeCatalog(reached: reached, seen: seen, pending: pending)
            try await recordDates(reached: reached, fresh: [], nowMs: reachedMs)
            locked { lastStamp = stamp }
            return []
        }
        let fresh = Celebrations.newlyReached(reached, seen: Set(seen + pending))
        if !fresh.isEmpty {
            let all = Celebrations.milestonesOf(pending + fresh.map(\.key))
            try await writeKeys(StatsSettingKeys.milestonesPending, all.map(\.key))
        }
        try await recordDates(reached: reached, fresh: fresh, nowMs: reachedMs)
        locked { lastStamp = stamp }
        if !fresh.isEmpty { announce(fresh) }
        return fresh
    }

    /// Catalogue changed (or version missing: earlier catalogue): pending ones stay pending, the other milestones reached
    /// now become seen silently. A new step above a pending one of the same kind (streak:14 above streak:7) would cover
    /// it as seen and the celebration would be lost (pending drops covered ones): it joins the pending ones, without
    /// notification. Seen first, then the version (closed halfway, the next check redoes the same).
    private func upgradeCatalog(reached: [Milestone], seen: [String], pending: [String]) async throws {
        let known = Set(seen + pending)
        let kept = Celebrations.milestonesOf(pending)
        let unknown = reached.filter { !known.contains($0.key) }
        let above = unknown.filter { m in kept.contains { $0.kind == m.kind && $0.value < m.value } }
        let silent = unknown.filter { !above.contains($0) }
        try await writeKeys(StatsSettingKeys.milestonesSeen, Self.unique(seen + Celebrations.initialSeen(silent)))
        if !above.isEmpty {
            let keys = Celebrations.milestonesOf(pending + above.map(\.key)).map(\.key)
            try await writeKeys(StatsSettingKeys.milestonesPending, keys)
        }
        try await saveCatalogVersion()
    }

    /// nowfrog: the date of the milestones reached in this check (`fresh`); the others reached without a date (before
    /// the history existed, first run, catalogue change) get an unknown one. Written only when something changes.
    private func recordDates(reached: [Milestone], fresh: [Milestone], nowMs: Int64) async throws {
        let raw = try await deps.settings.setting(StatsSettingKeys.milestonesReachedAt)
        let old = MilestoneHistory.parse(raw)
        let merged = MilestoneHistory.merge(old, reached: reached, fresh: fresh, nowMs: nowMs)
        if merged != old || raw == nil { try await deps.settings.setSetting(StatsSettingKeys.milestonesReachedAt, MilestoneHistory.encode(merged)) }
    }

    /// Notification and listeners must not stop nor slow the check: they run after, their errors do not count.
    private func announce(_ fresh: [Milestone]) {
        if let notify = deps.onReached {
            Task { try? await notify(fresh) }
        }
        let current = locked { Array(listeners.values) }
        for listener in current {
            Task { try? listener(fresh) }
        }
    }

    private func runPending() async throws -> [Milestone] {
        let keys = try await readKeys(StatsSettingKeys.milestonesPending) ?? []
        let seen = Celebrations.milestonesOf(try await readKeys(StatsSettingKeys.milestonesSeen) ?? [])
        // the app closed between the two writes of `celebrated` leaves among the pending ones a milestone already seen (or
        // a step lower than a seen one): it is not celebrated again, and the list is cleaned
        let left = keys.filter { k in
            guard let m = Celebrations.parseMilestoneKey(k) else { return false }
            return !Celebrations.coveredBy(m, seen)
        }
        if left.count != keys.count { try await writeKeys(StatsSettingKeys.milestonesPending, left) }
        return Celebrations.milestonesOf(left)
    }

    private func runCelebrated(_ ms: [Milestone]) async throws {
        if ms.isEmpty { return }
        let pending = try await readKeys(StatsSettingKeys.milestonesPending) ?? []
        // with a step the lower ones of the same kind still pending become seen too
        let covered = Celebrations.milestonesOf(pending).filter { Celebrations.coveredBy($0, ms) }
        let done = (ms + covered).map(\.key)
        let doneSet = Set(done)
        // seen missing: the next check marks them all (first run), here removing the celebrated ones is enough
        if let seen = try await readKeys(StatsSettingKeys.milestonesSeen) {
            try await writeKeys(StatsSettingKeys.milestonesSeen, Self.unique(seen + done))
        }
        try await writeKeys(StatsSettingKeys.milestonesPending, pending.filter { !doneSet.contains($0) })
    }

    /// Without duplicates, first occurrence order (JS `[...new Set(xs)]`).
    static func unique(_ xs: [String]) -> [String] {
        var seen = Set<String>()
        return xs.filter { seen.insert($0).inserted }
    }
}

/// The queries with `milestoneCounts` replaced (the tracker's heavy count memo).
private struct HeavyCountQueries: StatsQuerying {
    let inner: any StatsQuerying
    let counts: @Sendable ([OffsetSegment]) async throws -> MilestoneCounts

    func playBounds() async throws -> PlayBounds? { try await inner.playBounds() }
    func playsStamp() async throws -> PlaysStamp { try await inner.playsStamp() }
    func totals(_ r: StatsTimeRange) async throws -> StatsTotals { try await inner.totals(r) }
    func buckets(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsBuckets { try await inner.buckets(r, segs: segs) }
    func topArtists(_ r: StatsTimeRange, limit: Int) async throws -> [RankedArtist] { try await inner.topArtists(r, limit: limit) }
    func topTracks(_ r: StatsTimeRange, limit: Int, options: TopTracksOptions) async throws -> [RankedTrack] {
        try await inner.topTracks(r, limit: limit, options: options)
    }
    func periodSummary(_ r: StatsTimeRange, limit: Int) async throws -> StatsPeriodSummary { try await inner.periodSummary(r, limit: limit) }
    func firstPlays(_ keys: [String]) async throws -> [String: Int64] { try await inner.firstPlays(keys) }
    func discovery(_ r: StatsTimeRange, warmupEnd: Int64) async throws -> StatsDiscovery { try await inner.discovery(r, warmupEnd: warmupEnd) }
    func comebacks(_ r: StatsTimeRange, minGapMs: Int64) async throws -> [Comeback] { try await inner.comebacks(r, minGapMs: minGapMs) }
    func loops(_ r: StatsTimeRange, minPlays: Int, windowMs: Int64) async throws -> [LoopTrack] {
        try await inner.loops(r, minPlays: minPlays, windowMs: windowMs)
    }
    func mostSkipped(_ r: StatsTimeRange, limit: Int, minSkips: Int) async throws -> [SkippedTrack] {
        try await inner.mostSkipped(r, limit: limit, minSkips: minSkips)
    }
    func activeDays(_ segs: [OffsetSegment]) async throws -> [Int64] { try await inner.activeDays(segs) }
    func energy(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsEnergy { try await inner.energy(r, segs: segs) }
    func moodListening(_ r: StatsTimeRange) async throws -> [MoodListening] { try await inner.moodListening(r) }
    func palettes(_ urls: [String]) async throws -> [[String]] { try await inner.palettes(urls) }
    func milestoneCounts(_ segs: [OffsetSegment]) async throws -> MilestoneCounts { try await counts(segs) }
}
