import Foundation

/// What the time lived since birth was made of: estimated sleep, each content category, and everything else (living,
/// work, people). Music runs alongside the rest, so it is beside the bar, not a slice of it.
public struct TimeSpentComposition: Equatable, Sendable {
    public struct Slice: Equatable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable {
            case sleep
            case category(TimeSpentCategory)
            /// Everything else: living, work, people.
            case rest
        }

        public let kind: Kind
        public let minutes: Double
        /// Of the time lived.
        public let share: Double

        public init(kind: Kind, minutes: Double, share: Double) {
            self.kind = kind
            self.minutes = minutes
            self.share = share
        }

        public var id: Kind { kind }

        /// Sleep and books are estimates ("~").
        public var isEstimate: Bool {
            switch kind {
            case .sleep: return true
            case .category(let c): return c.isEstimate
            case .rest: return false
            }
        }
    }

    /// Hours of sleep a day in the estimate.
    public static let sleepHoursPerDay = 8.0

    /// Minutes lived so far.
    public let lived: Double
    /// Sleep, the content categories with any time (display order), the rest; shares add up to 1.
    public let slices: [Slice]
    public let music: Double
    public let musicShare: Double

    public init(lived: Double, slices: [Slice], music: Double, musicShare: Double) {
        self.lived = lived
        self.slices = slices
        self.music = music
        self.musicShare = musicShare
    }

    /// The content slices together.
    public var content: Double {
        slices.reduce(0) { if case .category = $1.kind { return $0 + $1.minutes }; return $0 }
    }

    public var contentShare: Double { lived > 0 ? content / lived : 0 }

    public static func make(ledger: TimeSpentLedger, clock: LifeClock, now: Date) -> TimeSpentComposition {
        let lived = clock.elapsed(at: now) / 60
        guard lived > 0 else { return TimeSpentComposition(lived: 0, slices: [], music: 0, musicShare: 0) }
        let sleep = lived * sleepHoursPerDay / 24
        let room = max(0, lived - sleep)
        let wanted = TimeSpentCategory.dedicated.map { ($0, ledger.total($0)) }.filter { $0.1 > 0 }
        let total = wanted.reduce(0) { $0 + $1.1 }
        // more content than the waking time (impossible data, e.g. a wrong birth date): scaled to fit
        let scale = total > room && total > 0 ? room / total : 1
        var slices = [Slice(kind: .sleep, minutes: sleep, share: sleep / lived)]
        var used = sleep
        for (c, m) in wanted {
            let fitted = m * scale
            used += fitted
            slices.append(Slice(kind: .category(c), minutes: fitted, share: fitted / lived))
        }
        let rest = max(0, lived - used)
        slices.append(Slice(kind: .rest, minutes: rest, share: rest / lived))
        let music = ledger.total(.music)
        return TimeSpentComposition(lived: lived, slices: slices, music: music, musicShare: music / lived)
    }
}

/// One or two encouraging lines about the numbers: never guilt, always what is still yours.
public enum TimeSpentInsights {
    /// A week counts as quieter from 5 % under the usual.
    static let quieterBy = 0.05

    public static func lines(_ c: TimeSpentComposition, week: TimeSpentWeek, weeksLeft: Int) -> [String] {
        let share = c.contentShare
        guard share > 0 else { return [] }
        var out = ["Content took \(TimeSpentFormat.percent(share)) of your life so far — the other \(TimeSpentFormat.percent(1 - share)) is yours."]
        if let change = week.change, change <= -quieterBy {
            out.append("\(Int((-change * 100).rounded()))% less than usual this week. That time was yours.")
        } else if week.averageWeek > 0, weeksLeft > 0 {
            let ahead = week.averageWeek * Double(weeksLeft)
            out.append("At this pace, in the ≈\(TimeSpentFormat.grouped(weeksLeft)) weeks ahead you'd spend ~\(TimeSpentFormat.span(ahead)) more on content. Every hour moved is yours to choose.")
        }
        return out
    }
}
