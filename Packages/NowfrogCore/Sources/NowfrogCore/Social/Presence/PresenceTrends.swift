import Foundation

/// Change over a period, as the cards show it (1D / 1W / 1M).
public enum PresencePeriod: String, CaseIterable, Sendable, Identifiable {
    case day, week, month

    public var id: String { rawValue }
    public var days: Int {
        switch self {
        case .day: return 1
        case .week: return 7
        case .month: return 30
        }
    }

    /// How much older than the target the comparison point may be: yesterday must really be yesterday,
    /// a week or a month ago may fall on a day without a snapshot.
    var toleranceDays: Int {
        switch self {
        case .day: return 0
        case .week: return 3
        case .month: return 7
        }
    }

    public var label: String {
        switch self {
        case .day: return "1D"
        case .week: return "1W"
        case .month: return "1M"
        }
    }
}

/// What a chart shows, counted back from the latest point.
public enum PresenceRange: String, CaseIterable, Sendable, Identifiable {
    case month, quarter, year, all

    public var id: String { rawValue }
    public var days: Int? {
        switch self {
        case .month: return 30
        case .quarter: return 91
        case .year: return 365
        case .all: return nil
        }
    }

    public var label: String {
        switch self {
        case .month: return "1M"
        case .quarter: return "3M"
        case .year: return "1Y"
        case .all: return "All"
        }
    }
}

public struct PresencePoint: Equatable, Sendable, Identifiable {
    public let day: String
    public let date: Date
    public let value: Double
    public var id: String { day }
}

public enum PresenceTrends {
    /// The metric's values from good readings, oldest first.
    public static func series(_ snapshots: [PresenceSnapshot], _ platform: PresencePlatform, _ metric: String) -> [PresencePoint] {
        snapshots.compactMap { s -> PresencePoint? in
            guard let r = s.reading(platform), r.status == .ok, let v = r.metrics[metric], let d = PresenceDay.date(s.date) else { return nil }
            return PresencePoint(day: s.date, date: d, value: v)
        }
        .sorted { $0.day < $1.day }
    }

    /// Latest value minus the value a period earlier; nil when there is no point close enough to compare.
    public static func delta(_ series: [PresencePoint], _ period: PresencePeriod) -> Double? {
        guard let last = series.last else { return nil }
        let target = last.date.addingTimeInterval(-Double(period.days) * 86400)
        let oldest = target.addingTimeInterval(-Double(period.toleranceDays) * 86400)
        guard let base = series.last(where: { $0.date <= target }), base.date >= oldest else { return nil }
        return last.value - base.value
    }

    /// The points within the range, counted back from the latest one.
    public static func clip(_ series: [PresencePoint], _ range: PresenceRange) -> [PresencePoint] {
        guard let days = range.days, let last = series.last else { return series }
        let from = last.date.addingTimeInterval(-Double(days) * 86400)
        return series.filter { $0.date >= from }
    }

    /// The platform's reading in the most recent snapshot that has one (any status).
    public static func latest(_ snapshots: [PresenceSnapshot], _ platform: PresencePlatform) -> (day: String, reading: PresenceReading)? {
        for s in snapshots.sorted(by: { $0.date > $1.date }) {
            if let r = s.reading(platform), r.status != .skipped { return (s.date, r) }
        }
        return nil
    }

    /// The most recent good reading.
    public static func latestGood(_ snapshots: [PresenceSnapshot], _ platform: PresencePlatform) -> (day: String, reading: PresenceReading)? {
        for s in snapshots.sorted(by: { $0.date > $1.date }) {
            if let r = s.reading(platform), r.status == .ok { return (s.date, r) }
        }
        return nil
    }
}
