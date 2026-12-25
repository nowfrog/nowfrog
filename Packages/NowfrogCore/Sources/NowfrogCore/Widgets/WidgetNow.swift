import Foundation

// The "Now" widget changes with the time of day: the morning agenda, the next thing during the day, the evening's
// episode or film, and at night today's time spent with a gentle nudge. The widget asks for a timeline entry at every
// period start (`NowPeriod.boundaries`), so it switches by itself without a new snapshot.

/// A part of the day, by the clock of the widget's calendar.
public enum NowPeriod: String, CaseIterable, Codable, Sendable {
    /// 05:00–10:59
    case morning
    /// 11:00–17:59
    case day
    /// 18:00–22:59
    case evening
    /// 23:00–04:59
    case night

    /// The hour the period starts.
    public var startHour: Int {
        switch self {
        case .morning: return 5
        case .day: return 11
        case .evening: return 18
        case .night: return 23
        }
    }

    public static func at(_ date: Date, calendar: Calendar) -> NowPeriod {
        let h = calendar.component(.hour, from: date)
        if h >= 23 || h < 5 { return .night }
        if h >= 18 { return .evening }
        if h >= 11 { return .day }
        return .morning
    }

    /// Every period start strictly after `after` and not later than `until`, in order.
    public static func boundaries(after: Date, until: Date, calendar: Calendar) -> [Date] {
        guard until > after else { return [] }
        var out: [Date] = []
        var day = calendar.startOfDay(for: after)
        // a couple of days at most: widget timelines are short
        for _ in 0..<4 {
            for p in [NowPeriod.morning, .day, .evening, .night] {
                guard let d = calendar.date(bySettingHour: p.startHour, minute: 0, second: 0, of: day) else { continue }
                if d > after && d <= until { out.append(d) }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
            if day > until { break }
        }
        return out.sorted()
    }
}

/// What the "Now" widget shows in a period, given what there is.
public enum NowFocus: String, Sendable, Equatable {
    /// Today's events and the reminders due (with their check boxes).
    case agenda
    /// The next thing: an event, a reminder or an episode.
    case nextUp
    /// Tonight's episode or film.
    case watch
    /// Today's time spent and a nudge towards rest.
    case rest

    public struct Inputs: Equatable, Sendable {
        /// Today's events left plus the reminders due.
        public var agenda: Int
        public var hasNext: Bool
        /// An episode or a film to watch.
        public var hasWatch: Bool
        public var hasTimeSpent: Bool

        public init(agenda: Int, hasNext: Bool, hasWatch: Bool, hasTimeSpent: Bool) {
            self.agenda = agenda
            self.hasNext = hasNext
            self.hasWatch = hasWatch
            self.hasTimeSpent = hasTimeSpent
        }
    }

    /// The period's own content when it has some, else the next thing, else the quiet "rest" page.
    public static func resolve(_ period: NowPeriod, _ i: Inputs) -> NowFocus {
        switch period {
        case .morning:
            if i.agenda > 0 { return .agenda }
            return i.hasNext ? .nextUp : .rest
        case .day:
            return i.hasNext ? .nextUp : (i.agenda > 0 ? .agenda : .rest)
        case .evening:
            if i.hasWatch { return .watch }
            return i.hasNext ? .nextUp : .rest
        case .night:
            return .rest
        }
    }
}

/// The night's line under today's time spent: kind, never scolding.
public enum NowNudge {
    public static func line(minutes: Double, limit: Int?) -> String {
        let m = minutes.isFinite ? max(0, minutes) : 0
        if m < 1 { return "A quiet day. Sleep well." }
        let spent = WidgetDuration.short(m) + " today"
        if let limit, limit > 0 {
            let l = Double(limit)
            if m >= l { return "\(spent), past your \(WidgetDuration.short(l)) limit. Screens off, rest now." }
            if m >= l * 0.85 { return "\(spent), close to your limit. Time to wind down." }
            return "\(spent), well within your limit. Sleep well."
        }
        return m >= 180 ? "\(spent). Time to wind down." : "\(spent). Sleep well."
    }
}

/// "45m", "1h 30m", "5h": the widgets' short durations.
public enum WidgetDuration {
    public static func short(_ minutes: Double) -> String {
        let total = minutes.isFinite ? max(0, Int(minutes.rounded())) : 0
        if total < 60 { return "\(total)m" }
        let h = total / 60, m = total % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
}
