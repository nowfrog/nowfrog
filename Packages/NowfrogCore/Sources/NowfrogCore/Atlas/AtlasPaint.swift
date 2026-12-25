import Foundation

/// Equirectangular projection of the globe texture (x = 0 at 180° W, y = 0 at the North Pole), the mapping the
/// app's sphere uses for its texture coordinates.
public enum AtlasProjection {
    public struct Pixel: Sendable, Equatable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public static func pixel(_ p: AtlasPoint, width: Double, height: Double) -> Pixel {
        Pixel(x: (p.lon + 180) / 360 * width, y: (90 - p.lat) / 180 * height)
    }

    /// The point under texture coordinates u, v (0...1).
    public static func point(u: Double, v: Double) -> AtlasPoint {
        AtlasPoint(lon: u * 360 - 180, lat: 90 - v * 180)
    }

    /// A ring in pixels. A ring that crosses the antimeridian is unwrapped (no jump across the whole texture) and
    /// comes back twice, shifted by the texture's width, so both of its halves are drawn.
    public static func pixelRings(_ ring: [AtlasPoint], width: Double, height: Double) -> [[Pixel]] {
        guard ring.count >= 3 else { return [] }
        var out: [Pixel] = []
        out.reserveCapacity(ring.count)
        var offset = 0.0
        var prev = ring[0].lon
        for p in ring {
            let d = p.lon - prev
            if d > 180 { offset -= 360 } else if d < -180 { offset += 360 }
            prev = p.lon
            out.append(pixel(AtlasPoint(lon: p.lon + offset, lat: p.lat), width: width, height: height))
        }
        let minX = out.map(\.x).min() ?? 0, maxX = out.map(\.x).max() ?? 0
        var rings = [out]
        if minX < 0 { rings.append(out.map { Pixel(x: $0.x + width, y: $0.y) }) }
        if maxX > width { rings.append(out.map { Pixel(x: $0.x - width, y: $0.y) }) }
        return rings
    }

    /// The flag box in pixels; a box past 180° E comes back twice too.
    public static func pixelBoxes(_ b: AtlasBox, width: Double, height: Double) -> [(x: Double, y: Double, w: Double, h: Double)] {
        let a = pixel(AtlasPoint(lon: b.west, lat: b.north), width: width, height: height)
        let w = b.width / 360 * width, h = b.height / 180 * height
        var out = [(x: a.x, y: a.y, w: w, h: h)]
        if a.x + w > width { out.append((x: a.x - width, y: a.y, w: w, h: h)) }
        return out
    }
}

/// What each country and unit is painted with, for a year and a style: the same for the globe texture and the
/// country maps (only the fill step differs between the styles).
public struct AtlasPaint: Sendable {
    public enum Fill: Sendable, Equatable {
        /// Plain colour.
        case color(AtlasPalette.RGB)
        /// The country's flag (lowercase ISO alpha-2) stretched over `box`, clipped to the unit.
        case flag(iso2: String, box: AtlasBox)
    }

    public let style: AtlasStyle
    public let dark: Bool
    public let stats: AtlasStats
    private let countries: [String: AtlasCountry]
    private let unitsById: [String: AtlasUnit]
    private let shares: [String: Double]
    private let year: Int?
    private let markedRegions: Set<String>
    private let markedCountries: Set<String>

    public init(file: AtlasFile, year: Int? = nil, style: AtlasStyle = .green, dark: Bool = false) {
        self.style = style
        self.dark = dark
        self.year = year
        stats = AtlasStats.compute(file, year: year)
        countries = Dictionary(file.countries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        unitsById = Dictionary(file.units.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        shares = Dictionary(stats.countries.map { ($0.id, $0.share) }, uniquingKeysWith: { a, _ in a })
        markedRegions = year == nil ? file.markedRegions : []
        markedCountries = year == nil ? file.markedCountries : []
    }

    public var ocean: AtlasPalette.RGB { AtlasPalette.oceanDeep(dark: dark) }
    public var shallow: AtlasPalette.RGB { AtlasPalette.oceanShallow(dark: dark) }
    public var border: AtlasPalette.RGB { AtlasPalette.border(dark: dark) }

    /// Land colour of a country (world layer): grey, greener with the share visited in the green style.
    public func countryFill(_ id: String) -> AtlasPalette.RGB {
        guard style == .green, let share = shares[id] else { return AtlasPalette.land(dark: dark) }
        return AtlasPalette.countryLand(tint: AtlasShade.countryTint(share: share, visited: true), dark: dark)
    }

    /// The whole country's fill when it was marked by hand as a country: its flag in the Flags style (nil otherwise:
    /// the green style tints the land).
    public func countryFlag(_ id: String) -> Fill? {
        guard style == .flags, markedCountries.contains(id), let c = countries[id], !c.iso2.isEmpty else { return nil }
        return .flag(iso2: c.iso2, box: AtlasBox(c.flagBox))
    }

    /// Fill of a region marked by hand as a whole: a light green (its flag in the Flags style), nil otherwise.
    public func regionFill(_ id: String, country: String) -> Fill? {
        guard markedRegions.contains(id) else { return nil }
        if style == .flags, let c = countries[country], !c.iso2.isEmpty { return .flag(iso2: c.iso2, box: AtlasBox(c.flagBox)) }
        return .color(AtlasPalette.green(level: 0.25, dark: dark).mixed(with: AtlasPalette.land(dark: dark), 0.35))
    }

    /// Regions marked by hand, by id.
    public var regionsMarked: Set<String> { markedRegions }

    /// Fill of a unit, nil when it was not visited (in the year).
    public func unitFill(_ id: String) -> Fill? {
        guard let u = unitsById[id], stats.visitedUnits.contains(id) else { return nil }
        switch style {
        case .green:
            let level = AtlasShade.level(days: u.days(in: year).count, photos: u.photos.count, manual: u.manual)
            return .color(AtlasPalette.green(level: level, dark: dark))
        case .flags:
            guard let c = countries[u.c], !c.iso2.isEmpty else {
                return .color(AtlasPalette.green(level: 0.6, dark: dark))
            }
            return .flag(iso2: c.iso2, box: AtlasBox(c.flagBox))
        }
    }

    /// Countries whose flag the texture needs (Flags style), lowercase ISO alpha-2.
    public var flagsNeeded: [String] {
        guard style == .flags else { return [] }
        return Array(Set(stats.countries.compactMap { countries[$0.id]?.iso2 }.filter { !$0.isEmpty })).sorted()
    }

    /// Stable key of what the texture shows: a new texture only when it changes.
    public var cacheKey: String {
        var h = Hasher64()
        h.add(style.rawValue)
        h.add(dark ? "d" : "l")
        h.add(year.map(String.init) ?? "all")
        for id in stats.visitedUnits.sorted() {
            h.add(id)
            if case let .color(c)? = unitFill(id) { h.add(String(format: "%.3f", c.g)) }
        }
        for id in markedRegions.sorted() { h.add("r:" + id) }
        for id in markedCountries.sorted() { h.add("c:" + id) }
        for c in stats.countries { h.add(c.id + String(format: ":%.4f", c.share)) }
        return h.hex
    }
}

/// FNV-1a 64-bit: stable across launches (Swift's Hasher is seeded per process).
struct Hasher64 {
    private var v: UInt64 = 0xcbf29ce484222325

    mutating func add(_ s: String) {
        for b in s.utf8 {
            v ^= UInt64(b)
            v = v &* 0x100000001b3
        }
        v ^= 0xff
        v = v &* 0x100000001b3
    }

    var hex: String { String(v, radix: 16) }
}
