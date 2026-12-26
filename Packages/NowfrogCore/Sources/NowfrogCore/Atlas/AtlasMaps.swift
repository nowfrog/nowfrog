import Foundation

// Atlas v4: the one world map (Apple Maps with our shapes on top): polygons with holes for MapKit and the level of
// detail of the shapes drawn at a zoom. Pure maths, tested on Windows; the drawing is in the app.

// MARK: - Polygons with holes

/// One polygon of a shape: its outer ring and the holes in it (lakes, an enclave cut out). Apple Maps needs them told
/// apart; our CoreGraphics drawing fills the rings even-odd and does not.
public struct AtlasPolygon: Sendable, Equatable {
    public var outer: [AtlasPoint]
    public var holes: [[AtlasPoint]]

    public init(outer: [AtlasPoint], holes: [[AtlasPoint]] = []) {
        self.outer = outer
        self.holes = holes
    }

    /// The rings of an even-odd shape as polygons: a ring inside an odd number of the others is a hole of the smallest
    /// ring around it; inside an even number (an island in a lake) it is a polygon of its own. Rings may come in any
    /// direction (the simplification on the PC does not keep it).
    public static func make(_ rings: [[AtlasPoint]]) -> [AtlasPolygon] {
        let rs = rings.filter { $0.count >= 3 }
        guard rs.count > 1 else { return rs.map { AtlasPolygon(outer: $0) } }
        let boxes = rs.map(Self.box)
        let areas = rs.map { abs(signedArea($0)) }
        var depth = [Int](repeating: 0, count: rs.count)
        var parent = [Int?](repeating: nil, count: rs.count)
        for i in rs.indices {
            let probes = probes(rs[i])
            for j in rs.indices where j != i && areas[j] > areas[i] {
                // most of the probes inside: a vertex shared with the ring around (simplified shapes touch) is not enough
                let inside = probes.filter { boxes[j].contains($0) && ringContains(rs[j], $0) }.count
                guard inside * 2 > probes.count else { continue }
                depth[i] += 1
                if let p = parent[i] { if areas[j] < areas[p] { parent[i] = j } } else { parent[i] = j }
            }
        }
        var polygons: [Int: AtlasPolygon] = [:]
        var order: [Int] = []
        for i in rs.indices where depth[i] % 2 == 0 {
            polygons[i] = AtlasPolygon(outer: rs[i])
            order.append(i)
        }
        for i in rs.indices where depth[i] % 2 == 1 {
            if let p = parent[i], polygons[p] != nil { polygons[p]?.holes.append(rs[i]) }
        }
        return order.compactMap { polygons[$0] }
    }

    /// The signed area in square degrees (positive counter-clockwise, lon east and lat north).
    public static func signedArea(_ ring: [AtlasPoint]) -> Double {
        guard ring.count >= 3 else { return 0 }
        var s = 0.0
        var j = ring.count - 1
        for i in 0..<ring.count {
            s += (ring[j].lon - ring[i].lon) * (ring[j].lat + ring[i].lat)
            j = i
        }
        return s / 2
    }

    /// Even-odd point in one ring.
    public static func ringContains(_ ring: [AtlasPoint], _ p: AtlasPoint) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[i], b = ring[j]
            if (a.lat > p.lat) != (b.lat > p.lat), p.lon < (b.lon - a.lon) * (p.lat - a.lat) / (b.lat - a.lat) + a.lon {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    static func box(_ ring: [AtlasPoint]) -> AtlasBox {
        var w = Double.infinity, s = Double.infinity, e = -Double.infinity, n = -Double.infinity
        for p in ring {
            w = min(w, p.lon); e = max(e, p.lon); s = min(s, p.lat); n = max(n, p.lat)
        }
        return AtlasBox(west: w, south: s, east: e, north: n)
    }

    /// A few points of the ring (two vertices and the middles of two edges) to test it against the others.
    static func probes(_ ring: [AtlasPoint]) -> [AtlasPoint] {
        let n = ring.count
        let a = ring[0], b = ring[1 % n], c = ring[n / 2], d = ring[(n / 2 + 1) % n]
        return [a, AtlasPoint(lon: (a.lon + b.lon) / 2, lat: (a.lat + b.lat) / 2), c,
                AtlasPoint(lon: (c.lon + d.lon) / 2, lat: (c.lat + d.lat) / 2)]
    }
}

extension AtlasOutline {
    /// The outline's rings as polygons with their holes.
    public var polygons: [AtlasPolygon] { AtlasPolygon.make(rings) }
}

// MARK: - Level of detail

/// What the map draws at a zoom, so land and sea always line up. The shapes come in three simplifications
/// (shapes.json: world 0.02°, regions 0.004°, units 0.0008°); a coarse coastline drawn over finer units leaves the sea
/// over land (New York, v2). So the land of the country is drawn from the coarsest layer that is still exact to under
/// a pixel at this zoom (the world outline far out, then the regions, then the union of the units), and the borders of
/// a coarser layer fade out before their error shows.
public enum AtlasFlatDetail {
    public static let worldTolerance = 0.02
    public static let regionTolerance = 0.004
    public static let unitTolerance = 0.0008

    public enum Land: Sendable, Equatable {
        case world, regions, units
    }

    /// The layer the country's land is drawn from at `pixelsPerDegree` (device pixels per degree of latitude).
    public static func land(pixelsPerDegree: Double, hasRegions: Bool, hasUnits: Bool, maxError: Double = 0.75) -> Land {
        if worldTolerance * pixelsPerDegree <= maxError || (!hasRegions && !hasUnits) { return .world }
        if hasRegions && (regionTolerance * pixelsPerDegree <= maxError || !hasUnits) { return .regions }
        return hasUnits ? .units : .regions
    }

    /// Opacity of the borders drawn from a layer simplified by `tolerance`: full while its error is under a pixel,
    /// gone at three.
    public static func borderAlpha(tolerance: Double, pixelsPerDegree: Double) -> Double {
        let error = tolerance * pixelsPerDegree
        return max(0, min(1, (3 - error) / 2))
    }
}

// MARK: - The world map

/// The rules of the one world map (v4): an Apple Maps view of the whole world, MapKit's own globe far out and street
/// level close in, with every visited place of every country drawn on top at the detail the zoom shows.
public enum AtlasWorldMap {
    /// Longitudes in view under which the header speaks of the country under the centre (wider: the world's totals).
    public static let countryBelowLongitudes = 32.0
    /// Longitudes in view under which the country under the centre gets its pack (every unit, for borders and the
    /// coating), so it is there before the units are big enough to scratch.
    public static let packBelowLongitudes = 24.0

    public static func showsCountry(visibleLongitudes: Double) -> Bool { visibleLongitudes < countryBelowLongitudes }

    public static func wantsPack(visibleLongitudes: Double) -> Bool { visibleLongitudes < packBelowLongitudes }

    /// Opacity of a visited country's light green tint by its width on screen (points): clear far out (where units are
    /// specks), gone once its units are big enough to read on their own.
    public static func countryTint(screenWidth: Double) -> Double {
        0.35 * max(0, min(1, (420 - screenWidth) / 300))
    }

    /// The smallest a shape is drawn (points across): smaller, it is a speck nobody can see but every tile pays for.
    public static let minimumShapePoints = 0.6

    /// `ring` with longitudes made continuous (a ring across the antimeridian goes past ±180 instead of jumping to the
    /// other side of the world), and the shifts (multiples of 360°) at which it must also be drawn so both sides of the
    /// antimeridian show it.
    public static func unwrapped(_ ring: [AtlasPoint]) -> (ring: [AtlasPoint], shifts: [Double]) {
        guard var prev = ring.first else { return ([], []) }
        var out = [prev]
        out.reserveCapacity(ring.count)
        for p in ring.dropFirst() {
            var lon = p.lon
            while lon - prev.lon > 180 { lon -= 360 }
            while lon - prev.lon < -180 { lon += 360 }
            let q = AtlasPoint(lon: lon, lat: p.lat)
            out.append(q)
            prev = q
        }
        let lo = out.map(\.lon).min() ?? 0, hi = out.map(\.lon).max() ?? 0
        var shifts: [Double] = [0]
        if lo < -180 { shifts.append(360) }
        if hi > 180 { shifts.append(-360) }
        return (out, shifts)
    }
}
