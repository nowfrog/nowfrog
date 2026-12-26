import Foundation

/// Counters of the Atlas section for one year (nil: every year): "N countries · N regions · N units" and, per country,
/// "312 / 7,896 comuni".
public struct AtlasStats: Sendable, Equatable {
    public struct Country: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var units: Int
        public var totalUnits: Int
        public var regions: Int
        public var totalRegions: Int
        public var unitLabel: String
        public var regionLabel: String
        public var photos: Int
        public var days: Int
        public var firstDay: String?
        public var lastDay: String?
        /// Marked by hand as a whole country.
        public var marked: Bool = false

        /// Share of the country's units visited, 0...1.
        public var share: Double { totalUnits > 0 ? min(1, Double(units) / Double(totalUnits)) : 0 }

        /// "312 / 7,896 comuni".
        public var headline: String { "\(AtlasStats.number(units)) / \(AtlasStats.number(totalUnits)) \(unitLabel)" }
    }

    public var year: Int?
    public var countries: [Country]
    public var regions: Int
    public var units: Int
    public var photos: Int
    /// Visited units of this year, by id.
    public var visitedUnits: Set<String>
    public var firstDay: String?
    /// Regions visited (through a unit or marked by hand), by id; a unit without region counts its country.
    public var visitedRegions: Set<String> = []

    public var countryCount: Int { countries.count }

    /// "N countries · N regions · N places".
    public var summary: String {
        [AtlasStats.plural(countries.count, "country", "countries"), AtlasStats.plural(regions, "region", "regions"),
         AtlasStats.plural(units, "place", "places")].joined(separator: " · ")
    }

    public static func compute(_ file: AtlasFile, year: Int? = nil) -> AtlasStats {
        let units = file.units.filter { $0.visited(in: year) }
        var byCountry: [String: [AtlasUnit]] = [:]
        for u in units { byCountry[u.c, default: []].append(u) }
        // whole regions and countries marked by hand: undated, so "every year" only
        var markedRegions: [String: Set<String>] = [:]
        if year == nil {
            let regionCountry = Dictionary(file.regions.map { ($0.id, $0.c) }, uniquingKeysWith: { a, _ in a })
            for r in file.markedRegions { markedRegions[regionCountry[r] ?? String(r.prefix(3)), default: []].insert(r) }
        }
        var countries: [Country] = []
        var regionIds = Set<String>()
        var photos = 0
        for c in file.countries {
            let us = byCountry[c.id] ?? []
            let marked = year == nil && file.markedCountries.contains(c.id)
            let regs = Set(us.map { $0.r ?? $0.c }).union(markedRegions[c.id] ?? [])
            guard !us.isEmpty || !regs.isEmpty || marked else { continue }
            regionIds.formUnion(regs.map { "\(c.id)|\($0)" })
            let days = us.flatMap { $0.days(in: year) }
            let ph = us.reduce(0) { $0 + photosCount($1, year: year) }
            photos += ph
            countries.append(Country(id: c.id, name: c.name, units: us.count, totalUnits: max(c.totalUnits, us.count),
                                     regions: regs.count, totalRegions: max(c.totalRegions, regs.count),
                                     unitLabel: c.unitLabel, regionLabel: c.regionLabel, photos: ph,
                                     days: Set(days).count, firstDay: days.min(), lastDay: days.max(), marked: marked))
        }
        countries.sort { ($0.units, $1.name) > ($1.units, $0.name) }
        let first = countries.compactMap(\.firstDay).min()
        return AtlasStats(year: year, countries: countries, regions: regionIds.count, units: units.count, photos: photos,
                          visitedUnits: Set(units.map(\.id)), firstDay: first,
                          visitedRegions: Set(regionIds.map { String($0.split(separator: "|", maxSplits: 1).last ?? "") }))
    }

    /// Photos of a unit in `year`: the share of its days in that year, rounded up (the file has no per-photo date;
    /// the app's grid filters the real photos by their own date).
    static func photosCount(_ u: AtlasUnit, year: Int?) -> Int {
        guard let year else { return u.photos.count }
        let d = u.days(in: year).count
        guard d > 0, !u.days.isEmpty else { return 0 }
        return max(1, Int((Double(u.photos.count) * Double(d) / Double(u.days.count)).rounded(.up)))
    }

    /// Years with at least one dated visit, newest first.
    public static func years(_ file: AtlasFile) -> [Int] {
        Set(file.units.flatMap { $0.years }).sorted(by: >)
    }

    static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(number(n)) \(n == 1 ? one : many)" }
}

/// "Pian piano": how green a visited unit is, from light (one day of photos) to deep (`cap` days or more), on a log scale.
public enum AtlasShade {
    public static let cap = 20

    /// 0 for no visit; 0.25 (one day) ... 1 (`cap` days). Undated photos only, or marked by hand: as one day.
    public static func level(days: Int, photos: Int = 0, manual: Bool = false, cap: Int = AtlasShade.cap) -> Double {
        let d = days > 0 ? days : (photos > 0 || manual ? 1 : 0)
        guard d > 0 else { return 0 }
        let t = log(Double(min(d, cap))) / log(Double(max(cap, 2)))
        return 0.25 + 0.75 * min(1, max(0, t))
    }

    /// How green a whole country reads from far away: grows with the share of its units visited. A country visited
    /// only as a whole (marked by hand, or through a region) reads as a little explored.
    public static func countryTint(share: Double, visited: Bool = false) -> Double {
        guard share > 0 else { return visited ? 0.2 : 0 }
        return min(1, 0.12 + 0.88 * sqrt(min(1, share)))
    }
}

/// Colours of the globe and the maps (RGB 0...1), light and dark, after Terrae: the sea a pleasant blue, unexplored
/// land a neutral grey, a visited country green in the app's accent (#248A3D) and its visited units a deeper green
/// (brighter in dark mode) that grows "pian piano" with the days of photos; thin light borders.
public enum AtlasPalette {
    public struct RGB: Sendable, Equatable {
        public var r: Double
        public var g: Double
        public var b: Double

        public init(_ r: Double, _ g: Double, _ b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }

        public init(hex: UInt32) {
            self.init(Double((hex >> 16) & 0xff) / 255, Double((hex >> 8) & 0xff) / 255, Double(hex & 0xff) / 255)
        }

        public func mixed(with o: RGB, _ t: Double) -> RGB {
            let t = min(1, max(0, t))
            return RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t)
        }

        /// Relative luminance (sRGB, WCAG).
        public var luminance: Double {
            func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
    }

    /// The app's accent (AccentColor): visited countries.
    public static let accent = RGB(hex: 0x248A3D)

    /// Open sea.
    public static func oceanDeep(dark: Bool) -> RGB { dark ? RGB(hex: 0x1F4F86) : RGB(hex: 0x5F9FDC) }
    /// Sea along the coasts, a little lighter.
    public static func oceanShallow(dark: Bool) -> RGB { dark ? RGB(hex: 0x2A5F99) : RGB(hex: 0x7DB3E5) }
    /// Unexplored land: neutral grey.
    public static func land(dark: Bool) -> RGB { dark ? RGB(hex: 0x62666D) : RGB(hex: 0xD4D6D9) }
    /// Borders: thin and light.
    public static func border(dark: Bool) -> RGB { dark ? RGB(hex: 0x2C2F34) : RGB(hex: 0xFFFFFF) }
    /// Region borders inside a country (the country map and the detail level).
    public static func regionBorder(dark: Bool) -> RGB { dark ? RGB(hex: 0x3A3E44) : RGB(hex: 0xF2F3F4) }
    /// A visited country: the accent.
    public static func visitedCountry(dark: Bool) -> RGB { dark ? RGB(hex: 0x2A8A43) : accent.mixed(with: RGB(1, 1, 1), 0.18) }
    /// A unit with one day of photos, and with `AtlasShade.cap` days.
    public static func lightGreen(dark: Bool) -> RGB { dark ? RGB(hex: 0x45B963) : RGB(hex: 0x2E7F41) }
    public static func deepGreen(dark: Bool) -> RGB { dark ? RGB(hex: 0x9BE8A8) : RGB(hex: 0x0F4F22) }

    /// A visited unit's fill for its `AtlasShade.level`.
    public static func green(level: Double, dark: Bool) -> RGB {
        lightGreen(dark: dark).mixed(with: deepGreen(dark: dark), (level - 0.25) / 0.75)
    }

    /// A visited unit on the country maps (nowfrog and Apple Maps): always clearly green, light (one day) to the accent
    /// (20+ days), brighter in Dark Mode. Never near black: v2's deepest green and the Flags style's German stripes read
    /// as black and red blobs on the Kreise map.
    public static func mapGreen(level: Double, dark: Bool) -> RGB {
        let t = (level - 0.25) / 0.75
        return dark ? RGB(hex: 0x3E9A58).mixed(with: RGB(hex: 0x8EE3A4), t) : RGB(hex: 0x86CF99).mixed(with: accent, t)
    }

    /// A country's land: grey, or the accent once visited (`tint` > 0).
    public static func countryLand(tint: Double, dark: Bool) -> RGB {
        tint > 0 ? visitedCountry(dark: dark) : land(dark: dark)
    }

    /// Text on the map (labels of countries and regions) and its halo.
    public static func label(dark: Bool) -> RGB { dark ? RGB(hex: 0xF1F2F4) : RGB(hex: 0x2B2E33) }
    public static func labelHalo(dark: Bool) -> RGB { dark ? RGB(hex: 0x1C1E22) : RGB(hex: 0xFFFFFF) }
}

/// Map styles of the Atlas section.
public enum AtlasStyle: String, CaseIterable, Sendable, Codable {
    /// Visited units green, deeper with more days (default).
    case green
    /// Visited units show their part of the country's flag.
    case flags

    public var title: String { self == .green ? "Green" : "Flags" }
}
