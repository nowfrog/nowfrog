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
    public static let sleepHoursPerDay = 7.5

    /// One of the three segments of the Life Clock bar.
    public struct Segment: Equatable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable { case sleep, content, yours }
        public let kind: Kind
        public let minutes: Double
        public let share: Double
        public var id: Kind { kind }
    }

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

    /// The bar: sleep, all content together, and the rest (yours); segments without time are left out. Music is never
    /// a segment.
    public var bar: [Segment] {
        guard lived > 0 else { return [] }
        let sleep = slices.first { $0.kind == .sleep }?.minutes ?? 0
        let rest = slices.first { $0.kind == .rest }?.minutes ?? 0
        return [Segment(kind: .sleep, minutes: sleep, share: sleep / lived),
                Segment(kind: .content, minutes: content, share: content / lived),
                Segment(kind: .yours, minutes: rest, share: rest / lived)].filter { $0.minutes > 0 }
    }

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

/// The one encouraging line about the numbers: never guilt, always what is still yours.
public enum TimeSpentInsights {
    /// A week counts as quieter from 5 % under the usual.
    static let quieterBy = 0.05

    /// A quieter week than usual is celebrated; otherwise the share of life that is not content. nil without content.
    public static func line(_ c: TimeSpentComposition, week: TimeSpentWeek) -> String? {
        let share = c.contentShare
        guard share > 0 else { return nil }
        if let change = week.change, change <= -quieterBy {
            return "\(Int((-change * 100).rounded()))% less than usual this week. That time was yours."
        }
        return "The other \(TimeSpentFormat.percent(1 - share)) is yours."
    }
}

/// The Time Spent box: one row per category with time (display order, a bar proportional to the biggest), the
/// categories without any collapsed into one line, and music apart (it plays alongside other things).
public struct TimeSpentOverview: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let category: TimeSpentCategory
        public let minutes: Double
        /// Of the biggest row, 0…1.
        public let fraction: Double
        public var id: TimeSpentCategory { category }
    }

    public let rows: [Row]
    /// Dedicated categories with no time yet.
    public let measuring: [TimeSpentCategory]
    public let music: Double

    public init(ledger: TimeSpentLedger) {
        let totals = TimeSpentCategory.dedicated.map { ($0, ledger.total($0)) }
        let top = totals.map(\.1).max() ?? 0
        rows = totals.filter { $0.1 > 0 }.map { Row(category: $0.0, minutes: $0.1, fraction: top > 0 ? $0.1 / top : 0) }
        measuring = totals.filter { $0.1 <= 0 }.map(\.0)
        music = ledger.total(.music)
    }

    /// "Measuring from now: Games, RSS"; nil when every category has time.
    public var measuringLine: String? {
        measuring.isEmpty ? nil : "Measuring from now: " + measuring.map(\.title).joined(separator: ", ")
    }
}

/// What the ⓘ sheet explains: every estimate and every number that is not what it seems.
public enum TimeSpentNotes {
    public static func lines(ledger: TimeSpentLedger, youtube: YouTubeDaily?) -> [String] {
        var out = [
            "Sleep is estimated at \(TimeSpentFormat.trimmedNumber(TimeSpentComposition.sleepHoursPerDay)) hours a day.",
            "Books are estimated at \(TimeSpentFormat.trimmedNumber(TimeSpentSources.bookMinutesPerPage)) minutes a page.",
            "YouTube & Shorts: an estimate from your Google Takeout watch history. Each view counts the video's full duration, capped at 60 minutes per view so livestreams don't inflate the total; Shorts are /shorts/ links or videos of 60 seconds or less. Videos played in Saved (reels, TikToks) are measured in nowfrog.",
        ]
        if let y = youtube, y.views > 0 {
            var s = "YouTube: \(TimeSpentFormat.grouped(y.views)) views of \(TimeSpentFormat.grouped(y.videos)) videos imported"
            s += y.pending > 0 ? "; \(TimeSpentFormat.grouped(y.pending)) durations still being looked up." : "."
            out.append(s)
        }
        for c in TimeSpentCategory.dedicated {
            let undated = ledger.undated(c)
            if undated > 0 {
                out.append("\(c.title): \(TimeSpentFormat.hours(undated)) without a date (in the totals, not on the grid or in This week).")
            }
        }
        out.append("RSS is measured in nowfrog while you read.")
        out.append("Music plays while you do other things, so it is not in the total.")
        return out
    }
}
