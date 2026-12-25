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

/// Colours of the globe and the maps (RGB 0...1), light and dark. Unexplored land is grey, visited land green,
/// the sea a calm, slightly desaturated blue (deep navy in dark mode).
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
    }

    /// Open sea (away from the coasts).
    public static func oceanDeep(dark: Bool) -> RGB { dark ? RGB(hex: 0x0E1E3A) : RGB(hex: 0x8DB4D6) }
    /// Sea near the coasts (lighter in light mode, a softer navy in dark mode).
    public static func oceanShallow(dark: Bool) -> RGB { dark ? RGB(hex: 0x1B3358) : RGB(hex: 0xB9D3E8) }
    public static func land(dark: Bool) -> RGB { dark ? RGB(hex: 0x3A3D42) : RGB(hex: 0xC9CBCD) }
    public static func border(dark: Bool) -> RGB { dark ? RGB(hex: 0x5C6067) : RGB(hex: 0x9B9EA2) }
    public static func lightGreen(dark: Bool) -> RGB { dark ? RGB(hex: 0x6FBF73) : RGB(hex: 0xA8DCA0) }
    public static func deepGreen(dark: Bool) -> RGB { dark ? RGB(hex: 0x1F8A3A) : RGB(hex: 0x1E7B34) }

    /// A visited unit's fill for its `AtlasShade.level`.
    public static func green(level: Double, dark: Bool) -> RGB {
        lightGreen(dark: dark).mixed(with: deepGreen(dark: dark), (level - 0.25) / 0.75)
    }

    /// A country's land under its visited units: grey turning green with the share visited.
    public static func countryLand(tint: Double, dark: Bool) -> RGB {
        land(dark: dark).mixed(with: lightGreen(dark: dark), tint * 0.7)
    }
}

/// Map styles of the Atlas section.
public enum AtlasStyle: String, CaseIterable, Sendable, Codable {
    /// Visited units green, deeper with more days (default).
    case green
    /// Visited units show their part of the country's flag.
    case flags

    public var title: String { self == .green ? "Green" : "Flags" }
}
