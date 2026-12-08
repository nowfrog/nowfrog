import Foundation

// Pure stats logic (SF `core/stats/insights.ts`): thresholds, day bands and personality, artist labels (new flame, old
// love, on repeat), rings, mood (energy of the plays) and period colours. Texts are built at call time with the
// translator: tables hold only keys.

/// Day band; `allCases` is the order of the bands, also for ties.
public enum StatsBand: String, Sendable, CaseIterable, Hashable {
    case morning, afternoon, evening, night
}

/// Local hours `[from, to)`; the night crosses midnight.
public struct BandHours: Equatable, Sendable {
    public var from: Int
    public var to: Int
    public init(from: Int, to: Int) { self.from = from; self.to = to }
    func contains(_ hour: Int) -> Bool { from < to ? hour >= from && hour < to : hour >= from || hour < to }
}

public enum MoodLevel: String, Sendable, CaseIterable {
    case calm, balanced, charged
}

/// An artist of an "old love" label.
public struct LabelArtist: Equatable, Sendable {
    public var key: String
    public var name: String
    public var artistId: String?
    public init(key: String, name: String, artistId: String? = nil) { self.key = key; self.name = name; self.artistId = artistId }
}

/// SF `ArtistLabel`.
public enum ArtistLabel: Equatable, Sendable {
    case newFlame(artist: RankedArtist)
    case oldLove(artist: LabelArtist, gapDays: Int)
    case inLoop(track: Track, plays: Int)
}

/// Today's rings: fractions 0...1 of `Insights.ringGoals`.
public struct StatsRings: Equatable, Sendable {
    public var plays: Double
    public var minutes: Double
    public var tracks: Double
    public init(plays: Double, minutes: Double, tracks: Double) { self.plays = plays; self.minutes = minutes; self.tracks = tracks }
}

/// Runs of days with plays: the current one and the best ever.
public struct StatsStreak: Equatable, Sendable {
    public var current: Int
    public var best: Int
    public init(current: Int, best: Int) { self.current = current; self.best = best }
}

public enum Insights {
    // Thresholds of the spec
    public static let newFlameDays = 30
    public static let newFlameTop = 10
    public static let oldLoveGapDays = 90
    public static let loopPlays = 5
    public static let loopWindowDays = 3
    public static let moodMinTracks = 20
    public static let quizMinTracks = 3
    public static let ringGoals = StatsRings(plays: 1, minutes: 30, tracks: 10)

    // Thresholds of the plan
    /// In the first days of history no artist is "new" (otherwise in the first year they all would be).
    public static let discoveryWarmupDays = 14
    public static let minSkips = 2
    public static let moodMinPlaysPerBucket = 3
    /// Mood: calm < moodCalmBelow <= balanced <= moodChargedAbove < charged.
    public static let moodCalmBelow = 0.4
    public static let moodChargedAbove = 0.6
    /// Minimum gap between the calmest and the most energetic band for the paired phrase.
    public static let moodPairMinDiff = 0.15
    /// Labels shown at most per kind.
    public static let labelsPerKind = 3

    static let dayMs: Int64 = 86_400_000

    public static let bands: [StatsBand: BandHours] = [
        .morning: BandHours(from: 5, to: 12),
        .afternoon: BandHours(from: 12, to: 18),
        .evening: BandHours(from: 18, to: 23),
        .night: BandHours(from: 23, to: 5),
    ]

    public static func hours(_ band: StatsBand) -> BandHours { bands[band] ?? BandHours(from: 0, to: 0) }

    public static func bandOf(_ hour: Int) -> StatsBand {
        StatsBand.allCases.first { hours($0).contains(hour) } ?? .night
    }

    /// Minutes per band from the minutes per hour (24 entries).
    public static func bandMinutes(_ byHour: [Double]) -> [StatsBand: Double] {
        var out: [StatsBand: Double] = [.morning: 0, .afternoon: 0, .evening: 0, .night: 0]
        for (hour, min) in byHour.enumerated() { out[bandOf(hour), default: 0] += min }
        return out
    }

    /// Band with the most minutes (ties: morning, afternoon, evening, night); nil without minutes.
    public static func personality(_ byHour: [Double]) -> StatsBand? {
        let minutes = bandMinutes(byHour)
        var best: StatsBand?
        for band in StatsBand.allCases {
            let m = minutes[band] ?? 0
            if m > 0 && (best == nil || m > (minutes[best!] ?? 0)) { best = band }
        }
        return best
    }

    /// Runs of days (SF re-exports `streak` from time.ts).
    public static func streak(_ days: [Int64], today: Int64) -> StatsStreak {
        let s = StatsTime.streak(days, today: today)
        return StatsStreak(current: s.current, best: s.best)
    }

    /// New flame: among the first `newFlameTop`, first play less than `newFlameDays` ago and after the warm-up. Old
    /// love: back after at least `oldLoveGapDays`. On repeat: at least `loopPlays` plays in the window. At most 3 per kind.
    public static func artistLabels(top: [RankedArtist], firstPlays: [String: Int64], comebacks: [Comeback], loops: [LoopTrack],
                                    now: Int64, warmupEnd: Int64) -> [ArtistLabel] {
        let since = max(now - Int64(newFlameDays) * dayMs, warmupEnd)
        let flames = top.prefix(newFlameTop).filter { a in
            guard let first = firstPlays[a.key] else { return false }
            return first >= since
        }
        let newFlames = flames.prefix(labelsPerKind).map { ArtistLabel.newFlame(artist: $0) }
        let oldLoves = comebacks.filter { $0.gapDays >= oldLoveGapDays }.prefix(labelsPerKind).map { c in
            ArtistLabel.oldLove(artist: LabelArtist(key: c.key, name: c.name, artistId: c.artistId), gapDays: c.gapDays)
        }
        let inLoop = loops.filter { $0.plays >= loopPlays }.prefix(labelsPerKind).map { ArtistLabel.inLoop(track: $0.track, plays: $0.plays) }
        return Array(newFlames) + Array(oldLoves) + Array(inLoop)
    }

    static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }

    private static func fraction(_ value: Double, _ goal: Double) -> Double { clamp01(value / goal) }

    /// Today's rings: fractions 0...1 of the goals.
    public static func rings(_ today: StatsTotals) -> StatsRings {
        StatsRings(plays: fraction(Double(today.plays), ringGoals.plays), minutes: fraction(today.minutes, ringGoals.minutes),
                   tracks: fraction(Double(today.tracks), ringGoals.tracks))
    }

    /// Energy 0...1 from integrated loudness (LUFS) and linear RMS.
    public static func energyScore(_ loudnessLufs: Double, _ rms: Double) -> Double {
        let loud = 0.5 * (loudnessLufs + 20) / 14
        let level = 0.5 * (20 * log10(max(rms, 1e-4)) + 30) / 24
        return clamp01(loud + level)
    }

    public static func moodLevel(_ score: Double) -> MoodLevel {
        if score < moodCalmBelow { return .calm }
        return score > moodChargedAbove ? .charged : .balanced
    }

    /// Energy per bucket (hour or weekday); nil where the plays are too few.
    public static func moodCurve(_ b: [EnergyBucket]) -> [Double?] {
        b.map { $0.plays < moodMinPlaysPerBucket ? nil : energyScore($0.loudness, $0.rms) }
    }

    /// Mood phrase from the energy per band: the calmest and the most energetic band if at least `moodPairMinDiff`
    /// apart and of different levels ("Mattine tranquille, serate cariche"), otherwise a steady phrase on the mean
    /// level. Without bands with data: "" (the mood card is not shown).
    public static func moodPhrase(_ byBand: [StatsBand: Double?], translator: SFTranslator) -> String {
        let known: [(band: StatsBand, score: Double)] = StatsBand.allCases.compactMap { band in
            guard let score = byBand[band] ?? nil else { return nil }
            return (band, score)
        }
        guard var calm = known.first else { return "" }
        var charged = calm
        for k in known {
            if k.score < calm.score { calm = k }
            if k.score > charged.score { charged = k }
        }
        let calmLevel = moodLevel(calm.score)
        let chargedLevel = moodLevel(charged.score)
        // same level in both bands («Mattine equilibrate, serate equilibrate»): steady phrase
        if charged.score - calm.score >= moodPairMinDiff && calmLevel != chargedLevel {
            let a = translator.t("stats.mood.\(calm.band.rawValue).\(calmLevel.rawValue)")
            let b = translator.t("stats.mood.\(charged.band.rawValue).\(chargedLevel.rawValue).mid")
            return translator.t("stats.mood.pair", ["a": .string(a), "b": .string(b)])
        }
        let mean = known.reduce(0) { $0 + $1.score } / Double(known.count)
        return translator.t("stats.mood.steady.\(moodLevel(mean).rawValue)")
    }

    /// Aurora colours of the period from the palettes of the most played covers: colours [4] and [0] of every palette as
    /// dominant; without palettes the fallback colours of the seed.
    public static func periodColors(_ palettes: [[String]], seed: String) -> [String] {
        var dominant: [String] = []
        for p in palettes {
            if p.count > 4 { dominant.append(p[4]) }
            if let first = p.first { dominant.append(first) }
        }
        if dominant.isEmpty { return Palette.fallbackAuroraColors(seed) }
        return Palette.auroraColors(dominant.map(Palette.hexToRgb))
    }
}
