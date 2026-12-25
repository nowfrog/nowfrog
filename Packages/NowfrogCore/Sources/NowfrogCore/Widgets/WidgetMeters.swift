import Foundation

// MARK: - Time spent gauge

/// Today's time against the daily total limit, as a fuel gauge. Without a limit the dial is the default day
/// (`TimeLimit.defaultMinutes(.total, .day)`), so the needle still means something.
public struct TimeGauge: Equatable, Sendable {
    public enum Level: String, Sendable {
        /// Under half.
        case low
        /// Half to 85 %.
        case mid
        /// 85 % up to the limit.
        case high
        /// At or past the limit.
        case over
    }

    public let used: Double
    public let limit: Double
    public let hasLimit: Bool

    public init(usedMinutes: Double, limitMinutes: Int?) {
        used = usedMinutes.isFinite ? max(0, usedMinutes) : 0
        if let l = limitMinutes, l > 0 {
            limit = Double(l)
            hasLimit = true
        } else {
            limit = Double(TimeLimit.defaultMinutes(.total, .day))
            hasLimit = false
        }
    }

    /// 0…1 of the dial.
    public var fraction: Double { min(1, used / limit) }
    /// Minutes past the limit (0 under it).
    public var overflow: Double { max(0, used - limit) }
    public var remaining: Double { max(0, limit - used) }

    public var level: Level {
        let f = used / limit
        if f >= 1 { return .over }
        if f >= 0.85 { return .high }
        if f >= 0.5 { return .mid }
        return .low
    }
}

// MARK: - Backlog wheel

/// The backlog wheel: a seeded pick from the games not started and the watchlist. The seed is the widget's own state
/// (`Widgets/wheel.json`): a re-roll writes a new one, the day's first pick comes from the date.
public enum BacklogWheel {
    /// SplitMix64: small, fast and well spread, the same on every platform.
    static func mix(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public static func pick(count: Int, seed: UInt64) -> Int? {
        guard count > 0 else { return nil }
        return Int(mix(seed) % UInt64(count))
    }

    /// The next seed, whose pick differs from `seed`'s whenever there is more than one item.
    public static func reroll(_ seed: UInt64, count: Int) -> UInt64 {
        var next = mix(seed ^ 0xA076_1D64_78BD_642F)
        if next == seed { next &+= 1 }
        guard count > 1, let current = pick(count: count, seed: seed) else { return next }
        for _ in 0..<64 where pick(count: count, seed: next) == current {
            next = mix(next)
        }
        if pick(count: count, seed: next) == current {
            // practically never: step to the neighbour
            next = seed &+ 1
            while pick(count: count, seed: next) == current { next &+= 1 }
        }
        return next
    }

    /// The day's seed when nobody re-rolled: the same all day, different tomorrow.
    public static func dailySeed(_ date: Date, calendar: Calendar) -> UInt64 {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let n = UInt64((c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0))
        return mix(n)
    }

    /// Games and films taken in turn (a game first), at most `limit`.
    public static func candidates(games: [WidgetItem], movies: [WidgetItem], limit: Int) -> [WidgetItem] {
        var out: [WidgetItem] = []
        var g = games.makeIterator(), m = movies.makeIterator()
        var more = true
        while more && out.count < limit {
            more = false
            if let x = g.next() { out.append(x); more = true }
            if out.count < limit, let x = m.next() { out.append(x); more = true }
        }
        return out
    }
}

// MARK: - Presence ticker

/// One platform on the ticker: the headline number, its change over the window and a 0…1 sparkline.
public struct WidgetTickerRow: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The platform's raw value.
    public var id: String
    public var platform: String
    public var label: String
    public var value: Double
    /// Latest minus the first point of the window.
    public var delta: Double?
    /// Oldest first, 0…1.
    public var spark: [Double]
    /// `nowfrog://open/presence/<platform>`
    public var link: String

    public init(id: String, platform: String, label: String, value: Double, delta: Double?, spark: [Double], link: String) {
        self.id = id
        self.platform = platform
        self.label = label
        self.value = value
        self.delta = delta
        self.spark = spark
        self.link = link
    }
}

public enum PresenceTicker {
    public enum Direction: String, Sendable { case up, down, flat }

    public struct Change: Equatable, Sendable {
        public let delta: Double
        /// Whole percent of the first value; nil from zero.
        public let percent: Int?
        public let direction: Direction
    }

    /// Last minus first; nil with fewer than two points.
    public static func change(_ values: [Double]) -> Change? {
        guard values.count >= 2, let first = values.first, let last = values.last else { return nil }
        let d = last - first
        let pct = first != 0 ? Int((d / abs(first) * 100).rounded()) : nil
        return Change(delta: d, percent: pct, direction: d > 0 ? .up : (d < 0 ? .down : .flat))
    }

    /// The latest `maxPoints` values scaled to 0…1 (a flat line sits at 0.5).
    public static func spark(_ values: [Double], maxPoints: Int) -> [Double] {
        let window = Array(values.suffix(max(0, maxPoints)))
        guard let lo = window.min(), let hi = window.max() else { return [] }
        guard hi > lo else { return window.map { _ in 0.5 } }
        return window.map { ($0 - lo) / (hi - lo) }
    }

    /// Every platform with a good reading: its headline metric over the last `maxPoints` days.
    public static func rows(_ snapshots: [PresenceSnapshot], maxPoints: Int) -> [WidgetTickerRow] {
        PresencePlatform.allCases.compactMap { p in
            guard let latest = PresenceTrends.latestGood(snapshots, p), let head = latest.reading.headline else { return nil }
            let values = PresenceTrends.series(snapshots, p, head.metric.key).map(\.value).suffix(max(1, maxPoints))
            return WidgetTickerRow(id: p.rawValue, platform: p.name, label: head.metric.label, value: head.value,
                                   delta: change(Array(values))?.delta, spark: spark(Array(values), maxPoints: maxPoints),
                                   link: ItemRoute.presence(p.rawValue).string)
        }
    }
}
