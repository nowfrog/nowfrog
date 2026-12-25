import Foundation

/// The Aurora theme's sky: three gradient stops that drift with the time of day (night, dawn, morning, noon, golden
/// hour, sunset, dusk), interpolated between keyframes. The widget's timeline has an entry every hour
/// (`hourlyDates`), so the page follows the day without the app running.
public enum WidgetAurora {
    public struct Stops: Equatable, Sendable {
        /// Top-leading, middle, bottom-trailing, 0xRRGGBB.
        public var top: UInt32
        public var middle: UInt32
        public var bottom: UInt32

        public var all: [UInt32] { [top, middle, bottom] }
    }

    /// (hour of the day, stops); the day wraps from the last back to the first.
    public static let keyframes: [(hour: Double, stops: Stops)] = [
        (0, Stops(top: 0x0B1030, middle: 0x123B5A, bottom: 0x0E6A5C)),    // night: the northern lights
        (5, Stops(top: 0x1A1640, middle: 0x3B2A6B, bottom: 0x1F4E6E)),    // before dawn
        (7, Stops(top: 0x3A2A6E, middle: 0xA8507A, bottom: 0xD9785A)),    // dawn
        (10, Stops(top: 0x1F5FA8, middle: 0x2E86A8, bottom: 0x2F9C8A)),   // morning
        (13, Stops(top: 0x1C5BB8, middle: 0x2F7FC0, bottom: 0x3A8FB0)),   // noon
        (17, Stops(top: 0x6A3C8C, middle: 0xB0587A, bottom: 0xC27A3E)),   // golden hour
        (19.5, Stops(top: 0x3A1E5E, middle: 0x9A3060, bottom: 0xC0502E)), // sunset
        (21.5, Stops(top: 0x1A1446, middle: 0x3A2470, bottom: 0x1E5468)), // dusk
    ]

    /// The stops at `hour` (0…24, fractions allowed).
    public static func stops(hour: Double) -> Stops {
        let h = (hour.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
        let frames = keyframes
        var i = frames.count - 1
        for (k, f) in frames.enumerated() where f.hour <= h { i = k }
        let a = frames[i]
        let b = frames[(i + 1) % frames.count]
        let span = (b.hour > a.hour ? b.hour : b.hour + 24) - a.hour
        let t = span > 0 ? (h - a.hour) / span : 0
        return Stops(top: mix(a.stops.top, b.stops.top, t), middle: mix(a.stops.middle, b.stops.middle, t),
                     bottom: mix(a.stops.bottom, b.stops.bottom, t))
    }

    public static func stops(at date: Date, calendar: Calendar) -> Stops {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return stops(hour: Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60)
    }

    /// Linear mix of two 0xRRGGBB colours, `t` in 0…1.
    public static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let t = min(1, max(0, t))
        func ch(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xff), y = Double((b >> shift) & 0xff)
            return UInt32((x + (y - x) * t).rounded()) << shift
        }
        return ch(16) | ch(8) | ch(0)
    }

    /// `dates` plus the start of every hour after `now`, up to `hours` ahead (sorted, no duplicates), so a timeline
    /// that changes by the hour has an entry each hour.
    public static func hourlyDates(_ dates: [Date], now: Date, calendar: Calendar, hours: Int = 24) -> [Date] {
        var out = Set(dates)
        if let start = calendar.dateInterval(of: .hour, for: now)?.start {
            for h in 1...max(1, hours) {
                if let d = calendar.date(byAdding: .hour, value: h, to: start) { out.insert(d) }
            }
        }
        if dates.isEmpty { out.insert(now) }
        return out.sorted()
    }
}

/// The Impressionist theme's background: one of this year's Wrapped paintings, a different one each day (the same all
/// day), drawn from small copies in the widget's asset catalog (`widget-` + the Wrapped asset name).
public enum WidgetImpressionist {
    public static let assetPrefix = "widget-"

    /// Every painting of the year's Wrapped theme, once each, in page order.
    public static func paintings(year: Int) -> [WrappedPainting] {
        let theme = WrappedThemes.theme(forYear: year)
        var seen = Set<String>()
        return WrappedPage.allCases.map { theme.painting(for: $0) }.filter { seen.insert($0.asset).inserted }
    }

    /// The painting behind the widget on `date`.
    public static func painting(on date: Date, calendar: Calendar) -> WrappedPainting? {
        let year = calendar.component(.year, from: date)
        let all = paintings(year: year)
        guard !all.isEmpty else { return nil }
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        return all[(day - 1) % all.count]
    }

    public static func assetName(_ p: WrappedPainting) -> String { assetPrefix + p.asset }
}
