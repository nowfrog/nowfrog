import Foundation

// Profile extras (SF `core/stats/profileExtras.ts`): listening since, the month's personality, streak, track on repeat,
// the month's artists, ring colours and the milestone board (one medal per kind, with what is missing to the next).
// Only aggregate queries, no history in memory.

public struct NextMilestone: Equatable, Sendable {
    public var milestone: Milestone
    /// What is missing, in the kind's unit (whole hours rounded up, plays, days, artists, ...).
    public var missing: Int
    public init(milestone: Milestone, missing: Int) { self.milestone = milestone; self.missing = missing }
}

/// A medal of the Profile board: one milestone kind.
public struct BoardMedal: Equatable, Sendable {
    public var kind: MilestoneKind
    /// The highest step reached: now, or already seen or pending (a milestone reached stays reached, also if Favorites
    /// or playlists go down); nil if none.
    public var top: Milestone?
    /// The step after `top` (or the first) with what is missing from the value now; nil with every step reached.
    public var next: NextMilestone?
    /// Progress towards `next`, 0...1, from the value now (1 without next).
    public var progress: Double
    public init(kind: MilestoneKind, top: Milestone?, next: NextMilestone?, progress: Double) {
        self.kind = kind; self.top = top; self.next = next; self.progress = progress
    }
}

public struct ProfileExtras: Equatable, Sendable {
    /// First play (ms).
    public var since: Int64?
    /// Band with the most hours in the current month.
    public var personality: StatsBand?
    /// Current run of days with plays.
    public var streak: Int
    /// Most played track in the last 7 local days, today included.
    public var loop: RankedTrack?
    /// The month's first artists by minutes.
    public var artists: [RankedArtist]
    /// 9 ring colours, from the covers of the month's first tracks.
    public var ringColors: [String]
    /// Milestone board: one medal per kind, reached ones first.
    public var medals: [BoardMedal]
}

/// Library reads of the profile extras: Favorites and playlists now, and the tracker's seen and pending keys.
public typealias ProfileLibrary = StatsSettingsStore & CollectionCounting

public enum ProfileExtrasLoader {
    /// Artists shown and tracks whose covers give the ring colours.
    static let artistLimit = 3
    static let colorTracks = 5
    /// Days of the loop window, today included.
    static let loopDays = 7
    /// Shortest streak shown under the name: one day is not a streak yet.
    public static let profileStreakMin = 2

    /// Emoji next to the personality under the name (animals only, after the name).
    static let personalityEmoji: [StatsBand: String] = [.morning: "🐦", .afternoon: "🦥", .evening: "🦊", .night: "🦉"]

    /// The board: for every kind the highest step reached (from `reached`, or among the `kept` milestones: seen and
    /// pending) and the step after, with what is missing and the progress counted from `have` (the values now: for the
    /// streak the current one, from which one starts again). Reached medals first, from the most important, then the
    /// others in catalogue order.
    public static func milestoneBoard(reached: MilestoneStats, have: MilestoneStats, kept: [Milestone]) -> [BoardMedal] {
        let medals = MilestoneKind.allCases.map { kind -> BoardMedal in
            let steps = Milestones.steps(kind)
            let level = kept.filter { $0.kind == kind }.map { Double($0.value) }.reduce(reached[kind], max)
            let top = steps.last { Double($0) <= level }
            let next = steps.first { Double($0) > level }
            let value = have[kind]
            let nextMilestone = next.map { n in
                NextMilestone(milestone: Milestone(kind: kind, value: n), missing: max(1, Int((Double(n) - value).rounded(.up))))
            }
            let progress = next.map { min(1, max(0, value / Double($0))) } ?? 1
            return BoardMedal(kind: kind, top: top.map { Milestone(kind: kind, value: $0) }, next: nextMilestone, progress: progress)
        }
        let done = medals.filter { $0.top != nil }.sorted { a, b in Celebrations.byImportance(a.top!, b.top!) }
        return done + medals.filter { $0.top == nil }
    }

    /// The board from data already read. What is reached is decided by the best streak (like the tracker), but what is
    /// MISSING is counted from the current streak: that is where one starts again. `seen`/`pending`: the tracker's keys.
    static func boardFrom(_ all: StatsTotals, _ days: StatsStreak, _ counts: MilestoneCounts, _ collection: CollectionCounts,
                          _ seen: String?, _ pending: String?) -> [BoardMedal] {
        let stats = Milestones.milestoneStatsFrom(all, bestStreak: days.best, counts: counts, library: collection)
        var have = stats
        have.streak = Double(days.current)
        let keys = (Celebrations.parseKeyList(seen) ?? []) + (Celebrations.parseKeyList(pending) ?? [])
        return milestoneBoard(reached: stats, have: have, kept: Celebrations.milestonesOf(keys))
    }

    /// Profile extras now. `library`: Favorites and playlists now, and the seen and pending milestones of the tracker,
    /// which stay reached on the board.
    public static func loadProfileExtras(_ q: any StatsQuerying, library: any ProfileLibrary, now: Date, calendar: Calendar = .current,
                                         offsetAt: StatsOffsetAt? = nil) async throws -> ProfileExtras {
        let offsets = StatsTime.offsets(offsetAt, calendar)
        let n = StatsTime.ymd(now, calendar)
        let month = StatsTimeRange(start: StatsTime.localMs(n.y, n.m, 1, calendar), end: StatsTime.localMs(n.y, n.m + 1, 1, calendar))
        let week = StatsTimeRange(start: StatsTime.localMs(n.y, n.m, n.d - (loopDays - 1), calendar),
                                  end: StatsTime.dayRange(now, calendar: calendar).end)
        let first = (try await q.playBounds())?.first
        let history = StatsTime.allTime(first, now: now, calendar: calendar).range
        let historySegs = try StatsTime.offsetSegments(history, offsetAt: offsets)
        let monthSegs = try StatsTime.offsetSegments(month, offsetAt: offsets)
        async let bucketsResult = q.buckets(month, segs: monthSegs)
        async let artistsResult = q.topArtists(month, limit: artistLimit)
        async let monthTracksResult = q.topTracks(month, limit: colorTracks, options: TopTracksOptions())
        async let loopsResult = q.topTracks(week, limit: 1, options: TopTracksOptions())
        async let activeDaysResult = q.activeDays(historySegs)
        async let allResult = q.totals(history)
        async let countsResult = q.milestoneCounts(historySegs)
        async let collectionResult = library.collectionCounts()
        async let seenResult = library.setting(StatsSettingKeys.milestonesSeen)
        async let pendingResult = library.setting(StatsSettingKeys.milestonesPending)
        let monthTracks = try await monthTracksResult
        let palettes = try await q.palettes(monthTracks.compactMap(\.track.artworkUrl))
        let days = Insights.streak(try await activeDaysResult, today: StatsTime.today(now, offsets))
        let medals = boardFrom(try await allResult, days, try await countsResult, try await collectionResult,
                               try await seenResult, try await pendingResult)
        return ProfileExtras(since: first, personality: Insights.personality((try await bucketsResult).byHour), streak: days.current,
                             loop: (try await loopsResult).first, artists: try await artistsResult,
                             ringColors: Insights.periodColors(palettes, seed: "profile-\(n.y)-\(n.m + 1)"), medals: medals)
    }

    /// Only the milestone board (Stats Milestones card): the same medals as the Profile, without the other reads.
    public static func loadMilestoneBoard(_ q: any StatsQuerying, library: any ProfileLibrary, now: Date, calendar: Calendar = .current,
                                          offsetAt: StatsOffsetAt? = nil) async throws -> [BoardMedal] {
        let offsets = StatsTime.offsets(offsetAt, calendar)
        let first = (try await q.playBounds())?.first
        let history = StatsTime.allTime(first, now: now, calendar: calendar).range
        let historySegs = try StatsTime.offsetSegments(history, offsetAt: offsets)
        async let activeDaysResult = q.activeDays(historySegs)
        async let allResult = q.totals(history)
        async let countsResult = q.milestoneCounts(historySegs)
        async let collectionResult = library.collectionCounts()
        async let seenResult = library.setting(StatsSettingKeys.milestonesSeen)
        async let pendingResult = library.setting(StatsSettingKeys.milestonesPending)
        let days = Insights.streak(try await activeDaysResult, today: StatsTime.today(now, offsets))
        return boardFrom(try await allResult, days, try await countsResult, try await collectionResult,
                         try await seenResult, try await pendingResult)
    }

    /// «ne mancano 12 ore» / «12 hours to go», with the plurals of the language.
    public static func milestoneMissingText(_ next: NextMilestone, translator: SFTranslator) -> String {
        translator.t("profile.milestone.\(next.milestone.kind.rawValue)", ["count": .number(Double(next.missing))])
    }

    /// Line under the name: «Nottambulo 🦉 · 5 giorni di fila 🐾». The personality is missing without plays in the month,
    /// the streak below `profileStreakMin` days; without both nil (no line).
    public static func profileMoodLine(personality: StatsBand?, streak: Int, translator: SFTranslator) -> String? {
        var parts: [String] = []
        if let p = personality {
            parts.append("\(Wrapped.personalityName(p, translator: translator)) \(personalityEmoji[p] ?? "")")
        }
        if streak >= profileStreakMin { parts.append(translator.t("profile.streak", ["count": .number(Double(streak))])) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The line under the name for VoiceOver: same text without emoji.
    public static func profileMoodLabel(personality: StatsBand?, streak: Int, translator: SFTranslator) -> String? {
        profileMoodLine(personality: personality, streak: streak, translator: translator).map(StatsText.withoutEmoji)
    }

    /// «Su Spotifrog dal 15 novembre 2026» from the first play (nil without plays). In Italian «dall'8» and «dall'11»: the
    /// only days of the month read with a vowel in front.
    public static func profileSinceLine(_ since: Int64?, translator: SFTranslator, calendar: Calendar = .current) -> String? {
        guard let since else { return nil }
        let d = StatsTime.date(since)
        let day = StatsTime.ymd(d, calendar).d
        let vowel = day == 8 || day == 11
        let date = translator.formats(timeZone: calendar.timeZone).dayMonth(d, withYear: true)
        return translator.t(vowel ? "profile.sinceVowel" : "profile.since", ["date": .string(date)])
    }
}
