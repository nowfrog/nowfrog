import Foundation

// Milestone catalogue (SF `core/stats/milestones.ts`): eleven kinds, each with its steps, and the value of every kind in
// one `MilestoneStats` computed in one go from aggregate queries and the library counts. Tracker, notifications,
// celebration and the Profile board all read from here. Texts are built at call time with the translator.

/// Milestone kinds, in catalogue order (also for importance ties).
public enum MilestoneKind: String, Sendable, CaseIterable, Hashable {
    case hours, plays, streak, artists, tracks, likes, playlists, night, fan, explorer, album
}

/// A milestone: one step (`value`) of a kind.
public struct Milestone: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var kind: MilestoneKind
    public var value: Int
    public init(kind: MilestoneKind, value: Int) { self.kind = kind; self.value = value }
    /// Stable key: `hours:100`, `streak:7`, `album:1`.
    public var key: String { "\(kind.rawValue):\(value)" }
    public var description: String { key }
}

/// Where you are for every kind: one number per kind, in the unit of its steps (`streak` = best run).
public struct MilestoneStats: Equatable, Sendable {
    /// Hours listened ever (all rows, also not counted).
    public var hours: Double
    public var plays: Double
    /// Best run of days in a row.
    public var streak: Double
    public var artists: Double
    public var tracks: Double
    public var likes: Double
    public var playlists: Double
    public var night: Double
    public var fan: Double
    public var explorer: Double
    public var album: Double

    public init(hours: Double = 0, plays: Double = 0, streak: Double = 0, artists: Double = 0, tracks: Double = 0,
                likes: Double = 0, playlists: Double = 0, night: Double = 0, fan: Double = 0, explorer: Double = 0,
                album: Double = 0) {
        self.hours = hours; self.plays = plays; self.streak = streak; self.artists = artists; self.tracks = tracks
        self.likes = likes; self.playlists = playlists; self.night = night; self.fan = fan; self.explorer = explorer
        self.album = album
    }

    public static let zero = MilestoneStats()

    public subscript(kind: MilestoneKind) -> Double {
        get {
            switch kind {
            case .hours: return hours
            case .plays: return plays
            case .streak: return streak
            case .artists: return artists
            case .tracks: return tracks
            case .likes: return likes
            case .playlists: return playlists
            case .night: return night
            case .fan: return fan
            case .explorer: return explorer
            case .album: return album
            }
        }
        set {
            switch kind {
            case .hours: hours = newValue
            case .plays: plays = newValue
            case .streak: streak = newValue
            case .artists: artists = newValue
            case .tracks: tracks = newValue
            case .likes: likes = newValue
            case .playlists: playlists = newValue
            case .night: night = newValue
            case .fan: fan = newValue
            case .explorer: explorer = newValue
            case .album: album = newValue
            }
        }
    }
}

/// Milestones reached (every step up to the value, included) and the first not reached of every kind.
public struct MilestoneSteps: Equatable, Sendable {
    public var reached: [Milestone]
    public var next: [Milestone]
    public init(reached: [Milestone], next: [Milestone]) { self.reached = reached; self.next = next }
}

public enum Milestones {
    /// Steps of every kind, from the 18/11 spec. The saved keys of the first three kinds (`hours:10`, `plays:100`,
    /// `streak:7`, ...) are all still steps.
    public static let catalog: [MilestoneKind: [Int]] = [
        // hours listened ever
        .hours: [1, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000],
        // counted plays ever
        .plays: [10, 50, 100, 250, 500, 1000, 2500, 5000, 10000, 25000, 50000],
        // days in a row (best run)
        .streak: [3, 7, 14, 30, 60, 100, 200, 365],
        // distinct artists with at least one counted play
        .artists: [10, 25, 50, 100, 250, 500, 1000],
        // distinct tracks with at least one counted play
        .tracks: [25, 100, 250, 500, 1000, 2500, 5000],
        // Favorites (now)
        .likes: [10, 50, 100, 250, 500, 1000],
        // playlists created by the user (now)
        .playlists: [1, 5, 10, 25],
        // counted plays between midnight and 5 (local time)
        .night: [10, 50, 100, 500],
        // counted plays of the most played artist
        .fan: [50, 100, 250, 500, 1000],
        // new artists (first counted play) in the best month
        .explorer: [5, 10, 25],
        // albums played straight through: at least 8 consecutive counted plays from the same album context, no skips
        .album: [1, 10, 50],
    ]

    /// Catalogue version (app_state `milestones.catalog`). When it changes, the first check marks every milestone
    /// already reached as seen, silently: no burst of celebrations at the update.
    public static let catalogVersion = 2

    public static func steps(_ kind: MilestoneKind) -> [Int] { catalog[kind] ?? [] }

    /// Milestones reached and the first not reached of every kind of `kinds` (default: the whole catalogue), in that
    /// order. A kind with every step reached has no next.
    public static func milestonesFrom(_ stats: MilestoneStats, kinds: [MilestoneKind] = MilestoneKind.allCases) -> MilestoneSteps {
        var reached: [Milestone] = []
        var next: [Milestone] = []
        for kind in kinds {
            let value = stats[kind]
            let steps = steps(kind)
            for step in steps where value >= Double(step) { reached.append(Milestone(kind: kind, value: step)) }
            if let first = steps.first(where: { value < Double($0) }) { next.append(Milestone(kind: kind, value: first)) }
        }
        return MilestoneSteps(reached: reached, next: next)
    }

    /// MilestoneStats from the All Time totals, the best run and the counts (queries and library).
    public static func milestoneStatsFrom(_ all: StatsTotals, bestStreak: Int, counts: MilestoneCounts,
                                          library: CollectionCounts) -> MilestoneStats {
        MilestoneStats(hours: all.minutes / 60, plays: Double(all.plays), streak: Double(bestStreak),
                       artists: Double(counts.artists), tracks: Double(all.tracks), likes: Double(library.likes),
                       playlists: Double(library.playlists), night: Double(counts.night), fan: Double(counts.fan),
                       explorer: Double(counts.explorer), album: Double(counts.album))
    }

    /// MilestoneStats right now: All Time totals, days with plays (best run) and milestone counts from aggregate
    /// queries; Favorites and playlists from the library (`library`, already read).
    public static func loadMilestoneStats(_ q: any StatsQuerying, library: CollectionCounts, now: Date,
                                          calendar: Calendar = .current, offsetAt: StatsOffsetAt? = nil) async throws -> MilestoneStats {
        let offsets = StatsTime.offsets(offsetAt, calendar)
        let bounds = try await q.playBounds()
        let history = StatsTime.allTime(bounds?.first, now: now, calendar: calendar)
        let segs = try StatsTime.offsetSegments(history.range, offsetAt: offsets)
        async let all = q.totals(history.range)
        async let days = q.activeDays(segs)
        async let counts = q.milestoneCounts(segs)
        let best = Insights.streak(try await days, today: StatsTime.today(now, offsets)).best
        return milestoneStatsFrom(try await all, bestStreak: best, counts: try await counts, library: library)
    }

    // MARK: texts

    /// «100 ore di musica», «7 giorni di fila», «1 album ascoltato tutto di fila» (no emoji: VoiceOver reads it).
    public static func milestoneName(_ m: Milestone, translator: SFTranslator) -> String {
        translator.t("stats.milestone.\(m.kind.rawValue)", ["count": .number(Double(m.value))])
    }

    /// «100 ore», «1000 ascolti», «10 di notte 🦉»: the value under the medal.
    public static func milestoneMedalText(_ m: Milestone, translator: SFTranslator) -> String {
        translator.t("profile.medals.\(m.kind.rawValue)", ["count": .number(Double(m.value))])
    }
}
