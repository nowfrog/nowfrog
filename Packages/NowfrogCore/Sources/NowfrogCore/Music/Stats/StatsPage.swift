import Foundation

// The Stats page (SF `core/stats/page.ts`), in two steps:
// 1. `loadStatsCore`: totals, comparison, charts, bars, clock, weekdays and colours. The part shown at once;
// 2. `loadStatsInsights`: mood, listening by mood, discovery, labels, skipped, streak, rings. Arrives later (the UI
//    fades it in) and starts from the result of the first.
// `loadStatsPage` joins them. `StatsLoader` adds the memo per period: reopening the page with no new plays does not
// redo the queries. Independent queries run together (`async let`); offset spans are computed once per period. Texts
// (period title, bar labels, mood phrase) are composed at every call from the data: the memo keeps only data, so a
// language change does not make it stale. Local time = the injected calendar (its time zone unless `offsetAt`).

public struct StatsBar: Equatable, Sendable {
    public var key: String
    public var label: String
    public var minutes: Double
    public init(key: String, label: String, minutes: Double) { self.key = key; self.label = label; self.minutes = minutes }
}

/// Mood of the period: energy 0...1 per hour (24) and per weekday (7, Monday = 0), nil with too few data.
public struct StatsMood: Equatable, Sendable {
    public var day: [Double?]
    public var week: [Double?]
    /// "Mattine tranquille, serate cariche".
    public var phrase: String
    /// Level of the mean energy of the period.
    public var level: MoodLevel
    public init(day: [Double?], week: [Double?], phrase: String, level: MoodLevel) {
        self.day = day; self.week = week; self.phrase = phrase; self.level = level
    }
}

/// SF page `Discovery` (renamed: `Discovery` is the discovery engine).
public struct StatsDiscoveryCard: Equatable, Sendable {
    /// Artists listened to for the first time in the period.
    public var count: Int
    /// Share of the period's counted minutes that went to them, 0...1.
    public var share: Double
    public var artists: [RankedArtist]
    /// The period ends within the first `Insights.discoveryWarmupDays` of history: no artist counts as new there, the
    /// card says so instead of «Nessun artista nuovo».
    public var warmup: Bool
    public init(count: Int, share: Double, artists: [RankedArtist], warmup: Bool) {
        self.count = count; self.share = share; self.artists = artists; self.warmup = warmup
    }
}

/// Charts of the page (up to `StatsPage.topLimit` entries per list).
public struct StatsTop: Equatable, Sendable {
    public var artists: [RankedArtist]
    public var tracks: [RankedTrack]
    public var albums: [RankedAlbum]
    public init(artists: [RankedArtist], tracks: [RankedTrack], albums: [RankedAlbum]) {
        self.artists = artists; self.tracks = tracks; self.albums = albums
    }
    public static let empty = StatsTop(artists: [], tracks: [], albums: [])
}

/// First part of the page.
public struct StatsCore: Equatable, Sendable {
    /// The requested period; All Time recomputed from the first play (allTime) to today.
    public var period: StatsPeriod
    /// "Questa settimana", "ottobre 2025", "Sempre"...
    public var label: String
    /// "dal 15 novembre" (sinceDate): the first play falls inside the period; always for All Time with plays.
    public var since: Date?
    /// First play ever (for canGoBack); nil without plays.
    public var firstPlay: Int64?
    /// Data fingerprint (StatsQueries.playsStamp): for the memo and the UI keys.
    public var stamp: String
    /// Internal detail for `loadStatsInsights`, not for the UI: offset spans of the period, reused later.
    public var segments: [OffsetSegment]
    public var totals: StatsTotals
    /// % change of the minutes on the comparison stretch (`comparisonFor`); nil for All Time or if it was empty.
    public var delta: Int?
    public var bars: [StatsBar]
    public var top: StatsTop
    /// Minutes per local hour, 24 entries.
    public var clock: [Double]
    /// Minutes per weekday, 7 entries, Monday = 0.
    public var weekdays: [Double]
    /// Band with the most minutes (Insights.personality); nil without plays.
    public var personality: StatsBand?
    /// 9 aurora colours from the palettes of the first tracks (fallback of the period if missing).
    public var colors: [String]
}

/// Second part of the page.
public struct StatsInsights: Equatable, Sendable {
    /// nil below `Insights.moodMinTracks` analysed tracks.
    public var mood: StatsMood?
    /// Listening per YouTube mood with a known title.
    public var moods: [MoodListening]
    /// nil for All Time.
    public var discovery: StatsDiscoveryCard?
    public var labels: [ArtistLabel]
    /// Up to `StatsPage.skippedLimit` tracks.
    public var skipped: [SkippedTrack]
    /// Streak and rings are about today and the whole history, whatever the period. The page's milestones are those of
    /// the Profile board (`ProfileExtras.loadMilestoneBoard`), read apart.
    public var streak: StatsStreak
    public var rings: StatsRings
}

/// The whole page (SF `StatsPage = StatsCore & StatsInsights`).
public struct StatsFullPage: Equatable, Sendable {
    public var core: StatsCore
    public var insights: StatsInsights
}

/// Profile preview: minutes and top artist of the current month, bars of the last 7 days.
public struct ProfilePreview: Equatable, Sendable {
    public var minutes: Double
    public var topArtist: RankedArtist?
    public var bars: [StatsBar]
}

public enum StatsPage {
    /// Chart entries of the page.
    public static let topLimit = 50
    /// Most skipped tracks shown.
    public static let skippedLimit = 5
    /// Tracks whose covers give the period colours.
    static let colorTracks = 5

    static let hourMs: Int64 = 3_600_000
    static let dayMs: Int64 = 86_400_000

    /// `localDay` number of the local midnight `d` (the calendar's date, like the periods).
    static func dayNumber(_ d: Date, _ cal: Calendar) -> Int64 {
        let p = StatsTime.ymd(d, cal)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let u = StatsTime.local(p.y, p.m, p.d, utc)
        return StatsTime.floorDiv(StatsTime.ms(u), dayMs)
    }

    /// Bars of `count` consecutive days from `first` (local midnight).
    static func dayBars(_ first: Date, _ count: Int, _ byDay: [Int64: Double], _ cal: Calendar,
                        label: (Date) -> String) -> [StatsBar] {
        let f = StatsTime.ymd(first, cal)
        return (0..<count).map { i in
            let d = StatsTime.local(f.y, f.m, f.d + i, cal)
            let k = dayNumber(d, cal)
            return StatsBar(key: "day:\(k)", label: label(d), minutes: byDay[k] ?? 0)
        }
    }

    /// Initial of the month ("G" for gennaio); with fallback formats (numeric month) the whole number.
    static func monthInitial(_ d: Date, _ fmt: SFFormats) -> String {
        let name = fmt.month(d, withYear: false)
        if let first = name.first, first.isNumber { return name }
        return name.first.map { String($0).uppercased() } ?? ""
    }

    private static func pad2(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }

    /// Bars of the period from `byDay`: week → 7 (weekday initial), month → one per day (day number), year → 12 (month
    /// initial), All Time → one per year from the first play. Days and months are the calendar's.
    public static func barsFor(_ p: StatsPeriod, byDay: [Int64: Double], now: Date, translator: SFTranslator,
                               calendar: Calendar = .current) -> [StatsBar] {
        let fmt = translator.formats(timeZone: calendar.timeZone)
        let start = StatsTime.date(p.start)
        let s = StatsTime.ymd(start, calendar)
        switch p.kind {
        case .week:
            return dayBars(start, 7, byDay, calendar) { fmt.weekdayNarrow($0) }
        case .month:
            let days = StatsTime.ymd(StatsTime.local(s.y, s.m + 1, 0, calendar), calendar).d
            return dayBars(start, days, byDay, calendar) { fmt.number(Double(StatsTime.ymd($0, calendar).d)) }
        case .year:
            var minutes = Array(repeating: 0.0, count: 12)
            for (k, min) in byDay {
                let d = StatsTime.ymd(StatsTime.dayToDate(k, calendar: calendar), calendar)
                if d.y == s.y { minutes[d.m] += min }
            }
            return minutes.enumerated().map { i, m in
                StatsBar(key: "month:\(s.y)-\(pad2(i + 1))", label: monthInitial(StatsTime.local(s.y, i, 1, calendar), fmt), minutes: m)
            }
        case .all:
            let from = s.y
            let to = max(from, StatsTime.ymd(StatsTime.date(p.end - 1), calendar).y)
            var minutes = Array(repeating: 0.0, count: to - from + 1)
            for (k, min) in byDay {
                let y = StatsTime.ymd(StatsTime.dayToDate(k, calendar: calendar), calendar).y
                if y >= from && y <= to { minutes[y - from] += min }
            }
            return minutes.enumerated().map { i, m in StatsBar(key: "year:\(from + i)", label: String(from + i), minutes: m) }
        }
    }

    // MARK: data (memo) and composition (texts, every time)

    /// Data of the first part, without texts.
    struct CoreData: Sendable {
        var period: StatsPeriod
        var firstPlay: Int64?
        var stamp: String
        var segments: [OffsetSegment]
        var totals: StatsTotals
        /// Comparison stretch and its totals, nil for All Time.
        var cmp: StatsTimeRange?
        var prev: StatsTotals?
        var top: StatsTop
        var buckets: StatsBuckets
        var palettes: [[String]]
    }

    /// Data of the second part, without texts.
    struct InsightsData: Sendable {
        var discovery: StatsDiscovery?
        var firstPlays: [String: Int64]
        var comebacks: [Comeback]
        var loops: [LoopTrack]
        var skipped: [SkippedTrack]
        var energy: StatsEnergy
        var moods: [MoodListening]
        var activeDays: [Int64]
        var today: StatsTotals
    }

    /// Comparison stretch (comparisonRange) with the elapsed stretch of the current period rounded down to the whole hour
    /// (the duration, not the time of day). It changes once an hour, so the comparison memo holds; for a past period it
    /// stays the whole previous period.
    public static func comparisonFor(_ p: StatsPeriod, now: Date, calendar: Calendar = .current) -> StatsTimeRange? {
        guard let cmp = StatsTime.comparisonRange(p, now: now, calendar: calendar) else { return nil }
        if !StatsTime.isCurrent(p, now: now) { return cmp }
        return StatsTimeRange(start: cmp.start, end: cmp.start + (cmp.end - cmp.start) / hourMs * hourMs)
    }

    /// All Time is recomputed from the first play: a period built earlier (or without plays) is corrected.
    static func normalize(_ p: StatsPeriod, _ firstPlay: Int64?, _ now: Date, _ cal: Calendar) -> StatsPeriod {
        p.kind == .all ? StatsTime.allTime(firstPlay, now: now, calendar: cal) : p
    }

    static func fetchCore(_ q: any StatsQuerying, _ p: StatsPeriod, _ now: Date, _ cal: Calendar, _ offsets: StatsOffsetAt,
                          _ data: PlaysStamp) async throws -> CoreData {
        let period = normalize(p, data.first, now, cal)
        let segments = try StatsTime.offsetSegments(period.range, offsetAt: offsets)
        let cmp = comparisonFor(period, now: now, calendar: cal)
        async let summary = q.periodSummary(period.range, limit: topLimit)
        async let prev = totalsIfAny(q, cmp)
        async let buckets = q.buckets(period.range, segs: segments)
        let s = try await summary
        let palettes = try await q.palettes(colorUrls(s.tracks))
        return CoreData(period: period, firstPlay: data.first, stamp: data.stamp, segments: segments, totals: s.totals, cmp: cmp,
                        prev: try await prev, top: StatsTop(artists: s.artists, tracks: s.tracks, albums: s.albums),
                        buckets: try await buckets, palettes: palettes)
    }

    private static func totalsIfAny(_ q: any StatsQuerying, _ r: StatsTimeRange?) async throws -> StatsTotals? {
        guard let r else { return nil }
        return try await q.totals(r)
    }

    /// Covers of the tracks that give the period colours.
    static func colorUrls(_ tracks: [RankedTrack]) -> [String] {
        tracks.prefix(colorTracks).compactMap(\.track.artworkUrl)
    }

    static func assembleCore(_ d: CoreData, _ now: Date, _ tr: SFTranslator, _ cal: Calendar) -> StatsCore {
        let delta = d.prev.flatMap { StatsTime.deltaPercent(d.totals.minutes, $0.minutes) }
        return StatsCore(period: d.period, label: StatsTime.periodLabel(d.period, now: now, translator: tr, calendar: cal),
                         since: StatsTime.sinceDate(d.period, firstPlayMs: d.firstPlay, calendar: cal), firstPlay: d.firstPlay,
                         stamp: d.stamp, segments: d.segments, totals: d.totals, delta: delta,
                         bars: barsFor(d.period, byDay: d.buckets.byDay, now: now, translator: tr, calendar: cal), top: d.top,
                         clock: d.buckets.byHour, weekdays: d.buckets.byWeekday, personality: Insights.personality(d.buckets.byHour),
                         colors: Insights.periodColors(d.palettes, seed: d.period.key))
    }

    /// End of the warm-up: midnight of the first play's day + `Insights.discoveryWarmupDays` (also for Wrapped).
    public static func warmupEnd(_ firstPlay: Int64?, now: Date, calendar: Calendar = .current) -> Int64 {
        let p = StatsTime.ymd(StatsTime.date(firstPlay ?? StatsTime.ms(now)), calendar)
        return StatsTime.localMs(p.y, p.m, p.d + Insights.discoveryWarmupDays, calendar)
    }

    static func fetchInsights(_ q: any StatsQuerying, _ core: StatsCore, _ now: Date, _ cal: Calendar,
                              _ offsets: StatsOffsetAt) async throws -> InsightsData {
        let r = core.period
        let history = StatsTime.allTime(core.firstPlay, now: now, calendar: cal)
        let historySegs = r.kind == .all && r.range == history.range
            ? core.segments : try StatsTime.offsetSegments(history.range, offsetAt: offsets)
        // first play ever only for the "new flame" candidates
        let keys = core.top.artists.prefix(Insights.newFlameTop).map(\.key)
        let warm = warmupEnd(core.firstPlay, now: now, calendar: cal)
        let dayMs = Self.dayMs
        async let discovery = discoveryIfAny(q, r, warm)
        async let firstPlays = q.firstPlays(Array(keys))
        async let comebacks = q.comebacks(r.range, minGapMs: Int64(Insights.oldLoveGapDays) * dayMs)
        async let loops = q.loops(r.range, minPlays: Insights.loopPlays, windowMs: Int64(Insights.loopWindowDays) * dayMs)
        async let skipped = q.mostSkipped(r.range, limit: skippedLimit, minSkips: Insights.minSkips)
        async let energy = q.energy(r.range, segs: core.segments)
        async let moods = q.moodListening(r.range)
        async let activeDays = q.activeDays(historySegs)
        async let today = q.totals(StatsTime.dayRange(now, calendar: cal))
        return InsightsData(discovery: try await discovery, firstPlays: try await firstPlays, comebacks: try await comebacks,
                            loops: try await loops, skipped: try await skipped, energy: try await energy, moods: try await moods,
                            activeDays: try await activeDays, today: try await today)
    }

    private static func discoveryIfAny(_ q: any StatsQuerying, _ r: StatsPeriod, _ warm: Int64) async throws -> StatsDiscovery? {
        if r.kind == .all { return nil }
        return try await q.discovery(r.range, warmupEnd: warm)
    }

    /// Weighted sum of energy buckets.
    static func mergeBuckets(_ bs: [EnergyBucket]) -> EnergyBucket {
        let plays = bs.reduce(0) { $0 + $1.plays }
        if plays == 0 { return .empty }
        let loudness = bs.reduce(0.0) { $0 + $1.loudness * Double($1.plays) } / Double(plays)
        let rms = bs.reduce(0.0) { $0 + $1.rms * Double($1.plays) } / Double(plays)
        return EnergyBucket(plays: plays, loudness: loudness, rms: rms)
    }

    /// Mood of the period from the energy of the analysed plays: nil below `Insights.moodMinTracks` analysed tracks.
    /// Curves per hour and per weekday, phrase from the day bands (each with at least `moodMinPlaysPerBucket` plays),
    /// level of the mean energy. Also for Wrapped.
    public static func moodSummary(_ energy: StatsEnergy, translator: SFTranslator) -> StatsMood? {
        guard energy.analyzedTracks >= Insights.moodMinTracks, let overall = energy.overall else { return nil }
        var byBand: [StatsBand: Double?] = [:]
        for band in StatsBand.allCases {
            let window = Insights.hours(band)
            let hours = energy.byHour.enumerated().filter { window.contains($0.offset) }.map(\.element)
            let b = mergeBuckets(hours)
            byBand[band] = b.plays < Insights.moodMinPlaysPerBucket ? .some(nil) : .some(Insights.energyScore(b.loudness, b.rms))
        }
        let phrase = Insights.moodPhrase(byBand, translator: translator)
        if phrase.isEmpty { return nil }
        return StatsMood(day: Insights.moodCurve(energy.byHour), week: Insights.moodCurve(energy.byWeekday), phrase: phrase,
                         level: Insights.moodLevel(Insights.energyScore(overall.loudness, overall.rms)))
    }

    static func assembleInsights(_ core: StatsCore, _ d: InsightsData, _ now: Date, _ tr: SFTranslator, _ cal: Calendar,
                                 _ offsets: StatsOffsetAt) -> StatsInsights {
        let days = Insights.streak(d.activeDays, today: StatsTime.today(now, offsets))
        let warm = warmupEnd(core.firstPlay, now: now, calendar: cal)
        let discovery = d.discovery.map {
            StatsDiscoveryCard(count: $0.artists.count, share: $0.minutesShare, artists: $0.artists, warmup: core.period.end <= warm)
        }
        let labels = Insights.artistLabels(top: core.top.artists, firstPlays: d.firstPlays, comebacks: d.comebacks, loops: d.loops,
                                           now: StatsTime.ms(now), warmupEnd: warm)
        return StatsInsights(mood: moodSummary(d.energy, translator: tr), moods: d.moods, discovery: discovery, labels: labels,
                             skipped: d.skipped, streak: days, rings: Insights.rings(d.today))
    }

    // MARK: API

    /// First part of the page (no memo).
    public static func loadStatsCore(_ q: any StatsQuerying, _ p: StatsPeriod, now: Date, translator: SFTranslator,
                                     calendar: Calendar = .current, offsetAt: StatsOffsetAt? = nil) async throws -> StatsCore {
        let offsets = StatsTime.offsets(offsetAt, calendar)
        let stamp = try await q.playsStamp()
        let data = try await fetchCore(q, p, now, calendar, offsets, stamp)
        return assembleCore(data, now, translator, calendar)
    }

    /// Second part of the page, from the result of the first (same `now`; no memo).
    public static func loadStatsInsights(_ q: any StatsQuerying, _ core: StatsCore, now: Date, translator: SFTranslator,
                                         calendar: Calendar = .current, offsetAt: StatsOffsetAt? = nil) async throws -> StatsInsights {
        let offsets = StatsTime.offsets(offsetAt, calendar)
        let data = try await fetchInsights(q, core, now, calendar, offsets)
        return assembleInsights(core, data, now, translator, calendar, offsets)
    }

    /// Whole page: the two parts in a row.
    public static func loadStatsPage(_ q: any StatsQuerying, _ p: StatsPeriod, now: Date, translator: SFTranslator,
                                     calendar: Calendar = .current, offsetAt: StatsOffsetAt? = nil) async throws -> StatsFullPage {
        let core = try await loadStatsCore(q, p, now: now, translator: translator, calendar: calendar, offsetAt: offsetAt)
        let insights = try await loadStatsInsights(q, core, now: now, translator: translator, calendar: calendar, offsetAt: offsetAt)
        return StatsFullPage(core: core, insights: insights)
    }

    /// Profile preview: minutes and top artist of the current month, bars of the last 7 days (today included, weekday
    /// initial).
    public static func loadProfilePreview(_ q: any StatsQuerying, now: Date, translator: SFTranslator, calendar: Calendar = .current,
                                          offsetAt: StatsOffsetAt? = nil) async throws -> ProfilePreview {
        let offsets = StatsTime.offsets(offsetAt, calendar)
        let n = StatsTime.ymd(now, calendar)
        let month = StatsTimeRange(start: StatsTime.localMs(n.y, n.m, 1, calendar), end: StatsTime.localMs(n.y, n.m + 1, 1, calendar))
        let first = StatsTime.local(n.y, n.m, n.d - 6, calendar)
        let week = StatsTimeRange(start: StatsTime.ms(first), end: StatsTime.dayRange(now, calendar: calendar).end)
        let segs = try StatsTime.offsetSegments(week, offsetAt: offsets)
        async let totals = q.totals(month)
        async let artists = q.topArtists(month, limit: 1)
        async let buckets = q.buckets(week, segs: segs)
        let fmt = translator.formats(timeZone: calendar.timeZone)
        let byDay = (try await buckets).byDay
        let bars = dayBars(first, 7, byDay, calendar) { fmt.weekdayNarrow($0) }
        return ProfilePreview(minutes: (try await totals).minutes, topArtist: (try await artists).first, bars: bars)
    }
}

// MARK: - loader with memo

/// Memo of async values with a size limit: the last used goes to the end, the oldest leaves. Two equal calls together run
/// once; an error does not stay in the memo.
final class StatsMemo<T: Sendable>: @unchecked Sendable {
    private struct Entry { let id: UUID; let task: Task<T, Error> }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private let maxEntries: Int

    init(maxEntries: Int) { self.maxEntries = maxEntries }

    func value(_ key: String, _ make: @escaping @Sendable () async throws -> T) async throws -> T {
        let entry = lookup(key, make)
        do {
            return try await entry.task.value
        } catch {
            drop(key, entry.id)
            throw error
        }
    }

    private func lookup(_ key: String, _ make: @escaping @Sendable () async throws -> T) -> Entry {
        lock.lock()
        defer { lock.unlock() }
        if let hit = entries[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        let entry = Entry(id: UUID(), task: Task { try await make() })
        entries[key] = entry
        order.append(key)
        while order.count > maxEntries {
            entries[order.removeFirst()] = nil
        }
        return entry
    }

    private func drop(_ key: String, _ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard entries[key]?.id == id else { return }
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries = [:]
        order = []
    }
}

/// Stats page with a memo per period (SF `createStatsLoader`). One instance for the app, next to the queries.
/// - Key: period + plays fingerprint (playsStamp) + today's local day (rings, streak, end of All Time) + the time zone
///   offset now (a time zone change changes local days and hours).
/// - Data is kept, not texts: title, bars and mood phrase are composed at every call (current language).
/// - The comparison of the current period depends on the hour (`comparisonFor`): if its stretch changed only that is
///   read (one totals query), also memoised per stretch.
/// - `invalidate()` after a backup restore; `palettesChanged()` after a palette is saved: at the next call only the
///   palettes of the charted tracks are re-read.
/// Track names and covers and followed artists stay stale until the next play (or invalidate): they are not in plays.
public final class StatsLoader: @unchecked Sendable {
    private struct CoreEntry: Sendable { var data: StatsPage.CoreData; var palettes: Int }

    private let q: any StatsQuerying
    private let calendar: Calendar
    private let offsets: StatsOffsetAt
    private let cores: StatsMemo<CoreEntry>
    /// Palettes re-read after palettesChanged, per core key and version.
    private let colors: StatsMemo<[[String]]>
    private let insightsMemo: StatsMemo<StatsPage.InsightsData>
    private let prevs: StatsMemo<StatsTotals>
    private let lock = NSLock()
    private var paletteVersion = 0

    public init(_ q: any StatsQuerying, calendar: Calendar = .current, offsetAt: StatsOffsetAt? = nil, maxEntries: Int = 12) {
        self.q = q
        self.calendar = calendar
        offsets = StatsTime.offsets(offsetAt, calendar)
        cores = StatsMemo(maxEntries: maxEntries)
        colors = StatsMemo(maxEntries: maxEntries)
        insightsMemo = StatsMemo(maxEntries: maxEntries)
        prevs = StatsMemo(maxEntries: maxEntries)
    }

    private var currentPaletteVersion: Int {
        lock.lock()
        defer { lock.unlock() }
        return paletteVersion
    }

    /// Part of the key that depends on `now`: local day and time zone offset.
    private func clockKey(_ now: Date) -> String {
        let n = StatsTime.ms(now)
        let offset = offsets(n)
        return "\(StatsTime.localDay(n, offsetMs: offset))|\(offset)"
    }

    public func core(_ p: StatsPeriod, now: Date = Date(), translator: SFTranslator) async throws -> StatsCore {
        let q = self.q, cal = calendar, offsets = self.offsets
        let data = try await q.playsStamp()
        let key = "\(p.key)|\(clockKey(now))|\(data.stamp)"
        let version = currentPaletteVersion
        let entry = try await cores.value(key) {
            CoreEntry(data: try await StatsPage.fetchCore(q, p, now, cal, offsets, data), palettes: version)
        }
        var d = entry.data
        // palettes saved after the read (also during: the version is taken before): only those are re-read
        let latest = currentPaletteVersion
        if entry.palettes != latest {
            let top = d.top.tracks
            d.palettes = try await colors.value("\(key)|\(latest)") { try await q.palettes(StatsPage.colorUrls(top)) }
        }
        // comparison of the current period: the stretch grows hour by hour
        let cmp = StatsPage.comparisonFor(d.period, now: now, calendar: cal)
        if cmp == d.cmp { return StatsPage.assembleCore(d, now, translator, cal) }
        if let cmp {
            d.prev = try await prevs.value("\(cmp.start)-\(cmp.end)|\(data.stamp)") { try await q.totals(cmp) }
        } else {
            d.prev = nil
        }
        d.cmp = cmp
        return StatsPage.assembleCore(d, now, translator, cal)
    }

    /// To call after `core` with its result and the same `now`.
    public func insights(_ core: StatsCore, now: Date = Date(), translator: SFTranslator) async throws -> StatsInsights {
        let q = self.q, cal = calendar, offsets = self.offsets
        let key = "\(core.period.key)|\(clockKey(now))|\(core.stamp)"
        let d = try await insightsMemo.value(key) { try await StatsPage.fetchInsights(q, core, now, cal, offsets) }
        return StatsPage.assembleInsights(core, d, now, translator, cal, offsets)
    }

    public func invalidate() {
        cores.clear()
        insightsMemo.clear()
        prevs.clear()
        colors.clear()
    }

    /// A new palette in the cache: the period colours are recomposed (only the palettes query).
    public func palettesChanged() {
        lock.lock()
        paletteVersion += 1
        lock.unlock()
    }
}
