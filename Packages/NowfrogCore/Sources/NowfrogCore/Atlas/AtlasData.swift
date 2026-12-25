import Foundation

/// `atlas/atlas.json`, written by the PC pipeline (tools/photos/nfphotos/atlas.py): the countries, regions and smallest
/// administrative units Andrea's photos were taken in. A place counts as visited through a photo with a position there,
/// or marked by hand (`AtlasMarks`, merged in with `merging(_:)`).
/// Private like Photos: never indexed, never on Today, widgets, Siri or Spotlight.
public struct AtlasFile: Codable, Sendable, Equatable {
    public var version: Int
    public var generated: String?
    public var countries: [AtlasCountry]
    public var regions: [AtlasRegion]
    public var provinces: [AtlasProvince]
    public var units: [AtlasUnit]
    /// Countries and regions marked by hand as a whole (after `merging(_:)`; never in the file).
    public var markedCountries: Set<String> = []
    public var markedRegions: Set<String> = []

    enum CodingKeys: String, CodingKey { case version, generated, countries, regions, provinces, units }

    public init(version: Int = 1, generated: String? = nil, countries: [AtlasCountry] = [], regions: [AtlasRegion] = [],
                provinces: [AtlasProvince] = [], units: [AtlasUnit] = []) {
        self.version = version
        self.generated = generated
        self.countries = countries
        self.regions = regions
        self.provinces = provinces
        self.units = units
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        generated = try c.decodeIfPresent(String.self, forKey: .generated)
        countries = try c.decodeIfPresent([AtlasCountry].self, forKey: .countries) ?? []
        regions = try c.decodeIfPresent([AtlasRegion].self, forKey: .regions) ?? []
        provinces = try c.decodeIfPresent([AtlasProvince].self, forKey: .provinces) ?? []
        units = try c.decodeIfPresent([AtlasUnit].self, forKey: .units) ?? []
    }

    public static func decode(_ data: Data) throws -> AtlasFile {
        try JSONDecoder().decode(AtlasFile.self, from: data)
    }

    public func country(_ id: String) -> AtlasCountry? { countries.first { $0.id == id } }
    public func region(_ id: String) -> AtlasRegion? { regions.first { $0.id == id } }
}

public struct AtlasSource: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var licence: String?
    public var url: String?

    public init(name: String, licence: String? = nil, url: String? = nil) {
        self.name = name
        self.licence = licence
        self.url = url
    }
}

public struct AtlasCountry: Codable, Sendable, Equatable, Identifiable {
    /// ISO 3166-1 alpha-3 (Natural Earth's code for the few without one).
    public var id: String
    /// Lowercase ISO alpha-2 ("it"), empty when there is none: the flag's name.
    public var iso2: String
    public var name: String
    /// Plural name of the smallest unit ("comuni", "communes", "counties"; "units" when unknown).
    public var unitLabel: String
    public var regionLabel: String
    public var totalUnits: Int
    public var totalRegions: Int
    /// [west, south, east, north]; east may exceed 180 when the box crosses the antimeridian.
    public var flagBox: [Double]
    public var sources: [AtlasSource]

    public init(id: String, iso2: String = "", name: String, unitLabel: String = "units", regionLabel: String = "regions",
                totalUnits: Int = 1, totalRegions: Int = 1, flagBox: [Double] = [0, 0, 0, 0], sources: [AtlasSource] = []) {
        self.id = id
        self.iso2 = iso2
        self.name = name
        self.unitLabel = unitLabel
        self.regionLabel = regionLabel
        self.totalUnits = totalUnits
        self.totalRegions = totalRegions
        self.flagBox = flagBox
        self.sources = sources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        iso2 = try c.decodeIfPresent(String.self, forKey: .iso2) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        unitLabel = try c.decodeIfPresent(String.self, forKey: .unitLabel) ?? "units"
        regionLabel = try c.decodeIfPresent(String.self, forKey: .regionLabel) ?? "regions"
        totalUnits = try c.decodeIfPresent(Int.self, forKey: .totalUnits) ?? 1
        totalRegions = try c.decodeIfPresent(Int.self, forKey: .totalRegions) ?? 1
        let box = try c.decodeIfPresent([Double].self, forKey: .flagBox) ?? []
        flagBox = box.count == 4 ? box : [0, 0, 0, 0]
        sources = (try? c.decodeIfPresent([AtlasSource].self, forKey: .sources)) ?? []
    }
}

public struct AtlasRegion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// Country id.
    public var c: String

    public init(id: String, name: String, c: String) {
        self.id = id
        self.name = name
        self.c = c
    }
}

/// Italian province / città metropolitana (the other countries have none).
public struct AtlasProvince: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var c: String
    public var r: String?

    public init(id: String, name: String, c: String, r: String? = nil) {
        self.id = id
        self.name = name
        self.c = c
        self.r = r
    }
}

/// A visited smallest unit (a comune in Italy): its photos newest first and the days they were taken.
public struct AtlasUnit: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var c: String
    public var r: String?
    public var p: String?
    public var photos: [String]
    /// Distinct "YYYY-MM-DD" days, ascending (undated photos add none).
    public var days: [String]
    /// Marked by hand (with or without photos there).
    public var manual: Bool

    public init(id: String, name: String, c: String, r: String? = nil, p: String? = nil, photos: [String] = [],
                days: [String] = [], manual: Bool = false) {
        self.id = id
        self.name = name
        self.c = c
        self.r = r
        self.p = p
        self.photos = photos
        self.days = days
        self.manual = manual
    }

    public init(from decoder: Decoder) throws {
        let k = try decoder.container(keyedBy: CodingKeys.self)
        manual = try k.decodeIfPresent(Bool.self, forKey: .manual) ?? false
        id = try k.decode(String.self, forKey: .id)
        name = try k.decodeIfPresent(String.self, forKey: .name) ?? id
        c = try k.decode(String.self, forKey: .c)
        r = try k.decodeIfPresent(String.self, forKey: .r)
        p = try k.decodeIfPresent(String.self, forKey: .p)
        photos = try k.decodeIfPresent([String].self, forKey: .photos) ?? []
        days = try k.decodeIfPresent([String].self, forKey: .days) ?? []
    }

    /// Days in `year` (all of them for nil).
    public func days(in year: Int?) -> [String] {
        guard let year else { return days }
        let prefix = String(format: "%04d-", year)
        return days.filter { $0.hasPrefix(prefix) }
    }

    /// Visited in `year` (nil: ever). Undated photos and marks by hand count only for "ever".
    public func visited(in year: Int?) -> Bool {
        year == nil ? (!photos.isEmpty || manual) : !days(in: year).isEmpty
    }

    public var firstDay: String? { days.first }
    public var lastDay: String? { days.last }
    public var years: Set<Int> { Set(days.compactMap { Int($0.prefix(4)) }) }
}

// MARK: - Shapes

/// `atlas/shapes.json`: simplified outlines. `world` = every country, `regions` = the regions of the visited countries,
/// `units` = the visited units. Rings are Google encoded polylines (lat, lon order, precision `q` digits), not closed,
/// filled even-odd.
public struct AtlasShapes: Codable, Sendable, Equatable {
    public var version: Int
    public var q: Int
    public var world: [AtlasShape]
    public var regions: [AtlasShape]
    public var units: [AtlasShape]

    public init(version: Int = 1, q: Int = 4, world: [AtlasShape] = [], regions: [AtlasShape] = [], units: [AtlasShape] = []) {
        self.version = version
        self.q = q
        self.world = world
        self.regions = regions
        self.units = units
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        q = try c.decodeIfPresent(Int.self, forKey: .q) ?? 4
        world = try c.decodeIfPresent([AtlasShape].self, forKey: .world) ?? []
        regions = try c.decodeIfPresent([AtlasShape].self, forKey: .regions) ?? []
        units = try c.decodeIfPresent([AtlasShape].self, forKey: .units) ?? []
    }

    public static func decode(_ data: Data) throws -> AtlasShapes {
        try JSONDecoder().decode(AtlasShapes.self, from: data)
    }

    /// Every shape decoded once (`AtlasOutline`), for drawing and hit tests.
    public func outlines() -> AtlasOutlines {
        AtlasOutlines(world: world.map { $0.outline(q: q) }, regions: regions.map { $0.outline(q: q) },
                      units: units.map { $0.outline(q: q) })
    }
}

public struct AtlasShape: Codable, Sendable, Equatable {
    public var id: String
    /// [west, south, east, north] of the simplified shape.
    public var b: [Double]
    public var r: [String]
    /// World layer only: the country's name and lowercase ISO alpha-2 (marking a country by hand).
    public var n: String?
    public var i2: String?

    public init(id: String, b: [Double], r: [String], n: String? = nil, i2: String? = nil) {
        self.id = id
        self.b = b
        self.r = r
        self.n = n
        self.i2 = i2
    }

    public func outline(q: Int) -> AtlasOutline {
        AtlasOutline(id: id, box: AtlasBox(b), rings: r.map { Polyline.decode($0, precision: q) }, name: n, iso2: i2)
    }
}

/// `atlas/countries/<ISO3>.json`: every region and unit of one country with outlines, fetched when the country opens,
/// so any place can be marked (or scratched) by hand, not only the photographed ones.
public struct AtlasCountryPack: Codable, Sendable, Equatable {
    public var version: Int
    public var build: String?
    public var country: AtlasCountry
    public var regions: [AtlasRegion]
    public var provinces: [AtlasProvince]
    /// Names only: no photos, no days.
    public var units: [AtlasUnit]
    public var shapes: AtlasShapes

    public init(version: Int = 1, build: String? = nil, country: AtlasCountry, regions: [AtlasRegion] = [],
                provinces: [AtlasProvince] = [], units: [AtlasUnit] = [], shapes: AtlasShapes = AtlasShapes()) {
        self.version = version
        self.build = build
        self.country = country
        self.regions = regions
        self.provinces = provinces
        self.units = units
        self.shapes = shapes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        build = try c.decodeIfPresent(String.self, forKey: .build)
        country = try c.decode(AtlasCountry.self, forKey: .country)
        regions = try c.decodeIfPresent([AtlasRegion].self, forKey: .regions) ?? []
        provinces = try c.decodeIfPresent([AtlasProvince].self, forKey: .provinces) ?? []
        units = try c.decodeIfPresent([AtlasUnit].self, forKey: .units) ?? []
        shapes = try c.decodeIfPresent(AtlasShapes.self, forKey: .shapes) ?? AtlasShapes()
    }

    public static func decode(_ data: Data) throws -> AtlasCountryPack {
        try JSONDecoder().decode(AtlasCountryPack.self, from: data)
    }
}

public struct AtlasPoint: Sendable, Equatable, Hashable {
    public var lon: Double
    public var lat: Double

    public init(lon: Double, lat: Double) {
        self.lon = lon
        self.lat = lat
    }
}

public struct AtlasBox: Sendable, Equatable {
    public var west: Double
    public var south: Double
    public var east: Double
    public var north: Double

    public init(west: Double, south: Double, east: Double, north: Double) {
        self.west = west
        self.south = south
        self.east = east
        self.north = north
    }

    public init(_ b: [Double]) {
        self.init(west: b.count == 4 ? b[0] : 0, south: b.count == 4 ? b[1] : 0, east: b.count == 4 ? b[2] : 0,
                  north: b.count == 4 ? b[3] : 0)
    }

    public var width: Double { east - west }
    public var height: Double { north - south }

    public func contains(_ p: AtlasPoint) -> Bool {
        p.lat >= south && p.lat <= north && ((p.lon >= west && p.lon <= east) || (p.lon + 360 >= west && p.lon + 360 <= east))
    }

    public func intersects(_ o: AtlasBox) -> Bool {
        !(o.east < west || o.west > east || o.north < south || o.south > north)
    }
}

/// A decoded shape: its rings of (lon, lat) points, filled even-odd.
public struct AtlasOutline: Sendable, Equatable, Identifiable {
    public var id: String
    public var box: AtlasBox
    public var rings: [[AtlasPoint]]
    /// World layer: the country's name and flag code.
    public var name: String?
    public var iso2: String?

    public init(id: String, box: AtlasBox, rings: [[AtlasPoint]], name: String? = nil, iso2: String? = nil) {
        self.id = id
        self.box = box
        self.rings = rings
        self.name = name
        self.iso2 = iso2
    }

    /// Even-odd point in polygon over every ring (holes and islands included).
    public func contains(_ p: AtlasPoint) -> Bool {
        guard box.contains(p) else { return false }
        var inside = false
        for ring in rings where ring.count >= 3 {
            var j = ring.count - 1
            for i in 0..<ring.count {
                let a = ring[i], b = ring[j]
                if (a.lat > p.lat) != (b.lat > p.lat),
                   p.lon < (b.lon - a.lon) * (p.lat - a.lat) / (b.lat - a.lat) + a.lon {
                    inside.toggle()
                }
                j = i
            }
        }
        return inside
    }
}

public struct AtlasOutlines: Sendable, Equatable {
    public var world: [AtlasOutline]
    public var regions: [AtlasOutline]
    public var units: [AtlasOutline]

    public init(world: [AtlasOutline] = [], regions: [AtlasOutline] = [], units: [AtlasOutline] = []) {
        self.world = world
        self.regions = regions
        self.units = units
    }

    /// The country at a point of the globe (tap), nil at sea.
    public func country(at p: AtlasPoint) -> String? { world.first { $0.contains(p) }?.id }
    /// The visited unit at a point of a country's map (tap), nil outside every visited unit.
    public func unit(at p: AtlasPoint) -> String? { units.first { $0.contains(p) }?.id }
    /// The region at a point (a country pack's regions or the visited countries' ones).
    public func region(at p: AtlasPoint) -> String? { regions.first { $0.contains(p) }?.id }

    /// These outlines plus another set's (a country pack's), without repeating an id.
    public func adding(_ o: AtlasOutlines) -> AtlasOutlines {
        func merge(_ a: [AtlasOutline], _ b: [AtlasOutline]) -> [AtlasOutline] {
            let have = Set(a.map(\.id))
            return a + b.filter { !have.contains($0.id) }
        }
        return AtlasOutlines(world: merge(world, o.world), regions: merge(regions, o.regions), units: merge(units, o.units))
    }
}

/// Google's encoded polyline algorithm (lat, lon pairs).
public enum Polyline {
    public static func decode(_ s: String, precision: Int = 4) -> [AtlasPoint] {
        let bytes = Array(s.utf8)
        let f = pow(10.0, Double(precision))
        var out: [AtlasPoint] = []
        out.reserveCapacity(bytes.count / 4)
        var i = 0, lat = 0, lon = 0
        func next() -> Int? {
            var result = 0, shift = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : result >> 1 }
            }
            return nil
        }
        while i < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat
            lon += dLon
            out.append(AtlasPoint(lon: Double(lon) / f, lat: Double(lat) / f))
        }
        return out
    }

    public static func encode(_ points: [AtlasPoint], precision: Int = 4) -> String {
        let f = pow(10.0, Double(precision))
        var out = [UInt8](), pLat = 0, pLon = 0
        for p in points {
            let iLat = Int((p.lat * f).rounded()), iLon = Int((p.lon * f).rounded())
            for d in [iLat - pLat, iLon - pLon] {
                var v = d < 0 ? ~(d << 1) : d << 1
                while v >= 0x20 {
                    out.append(UInt8((0x20 | (v & 0x1F)) + 63))
                    v >>= 5
                }
                out.append(UInt8(v + 63))
            }
            pLat = iLat
            pLon = iLon
        }
        return String(decoding: out, as: UTF8.self)
    }
}
