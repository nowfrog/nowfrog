import Foundation

// Atlas v3: the flat country maps (ours, drawn from the shapes, and Apple Maps with our shapes as overlays), their
// names and their level of detail. Pure maths, tested on Windows; the drawing is in the app.

/// Which map the country and detail maps use. The 3D globe is always ours.
public enum AtlasMapStyle: String, CaseIterable, Sendable, Codable {
    /// Apple Maps under our shapes: Apple's own names, roads and zoom; the visited places and the coating on top.
    case apple
    /// The map drawn on the phone from the shapes only (no tiles).
    case nowfrog

    /// Andrea: Apple Maps for the flat country map unless chosen otherwise.
    public static let standard = AtlasMapStyle.apple

    public var title: String { self == .apple ? "Apple Maps" : "nowfrog" }
}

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

// MARK: - Level of detail of the flat map

/// What the flat map draws at a zoom, so land and sea always line up. The shapes come in three simplifications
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

extension AtlasFlatProjection {
    /// The closest the flat map zooms: about 6 m per point, as close as the units' own detail (~90 m) makes sense
    /// and more (Andrea: "zoom much closer").
    public static let closestPointsPerDegree = 111_320.0 / 6

    /// The largest `scale` for this fit.
    public var maxScale: Double { max(60, Self.closestPointsPerDegree / max(fitScale, 1e-9)) }

    /// View points per degree of latitude at the current zoom.
    public var pointsPerDegree: Double { fitScale * scale }

    /// The part of the world in view (lon/lat), unwrapped around the map's centre.
    public var visibleBox: AtlasBox {
        let k = max(pointsPerDegree, 1e-9)
        let cx = (box.west + box.east) / 2, cy = (box.south + box.north) / 2
        let west = cx + (0 - width / 2 - offsetX) / (squeeze * k), east = cx + (width - width / 2 - offsetX) / (squeeze * k)
        let north = cy - (0 - height / 2 - offsetY) / k, south = cy - (height - height / 2 - offsetY) / k
        return AtlasBox(west: west, south: south, east: east, north: north)
    }

    /// The projection fitted on `focus` (a part of the box: where the globe was looking when it handed over).
    public func focused(on focus: AtlasBox) -> AtlasFlatProjection {
        var p = self
        let fw = max(focus.width * squeeze, 1e-6), fh = max(focus.height, 1e-6)
        let k = min((width - 2 * padding) / fw, (height - 2 * padding) / fh)
        p.scale = max(1, min(maxScale, k / max(fitScale, 1e-9)))
        let mid = AtlasPoint(lon: (focus.west + focus.east) / 2, lat: (focus.south + focus.north) / 2)
        p.offsetX = 0
        p.offsetY = 0
        let v = p.view(mid)
        p.offsetX = width / 2 - v.x
        p.offsetY = height / 2 - v.y
        return p.clamped()
    }
}

// MARK: - Names on the map

/// A name that could go on the map, in view points.
public struct AtlasLabelCandidate: Sendable, Equatable {
    public enum Kind: Int, Sendable, Comparable {
        case country = 0, region = 1, unit = 2, neighbour = 3

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: String
    public var kind: Kind
    /// Where the name's centre goes.
    public var x: Double
    public var y: Double
    /// The name's size on screen.
    public var width: Double
    public var height: Double
    /// The size of its place on screen (the shape's main box).
    public var placeWidth: Double
    public var placeHeight: Double

    public init(id: String, kind: Kind, x: Double, y: Double, width: Double, height: Double, placeWidth: Double,
                placeHeight: Double) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.placeWidth = placeWidth
        self.placeHeight = placeHeight
    }
}

public struct AtlasPlacedLabel: Sendable, Equatable {
    public var id: String
    public var x: Double
    public var y: Double
    /// 0...1: names fade in as their place grows on screen and out when it is far bigger than the view.
    public var alpha: Double
}

/// Which names show, and how strongly: a name shows once its place is wider than it (fading in between 0.85× and
/// 1.25× its width), a region's fades out once the region is much wider than the view (then the units' names take
/// over); bigger kinds and bigger places first, and a name that would touch one already placed is left out.
public enum AtlasLabelPlacer {
    public static func alpha(_ c: AtlasLabelCandidate, viewWidth: Double) -> Double {
        let fit = min(c.placeWidth / max(c.width, 1), c.placeHeight / max(c.height * 1.6, 1))
        var a = max(0, min(1, (fit - 0.85) / 0.4))
        if c.kind == .region || c.kind == .country || c.kind == .neighbour {
            let big = c.placeWidth / max(viewWidth, 1)
            a *= max(0, min(1, (3.2 - big) / 1.4))
        }
        return a
    }

    public static func place(_ candidates: [AtlasLabelCandidate], viewWidth: Double, viewHeight: Double,
                             margin: Double = 6) -> [AtlasPlacedLabel] {
        let ordered = candidates.sorted {
            $0.kind != $1.kind ? $0.kind < $1.kind : $0.placeWidth * $0.placeHeight > $1.placeWidth * $1.placeHeight
        }
        var taken: [(x0: Double, y0: Double, x1: Double, y1: Double)] = []
        var out: [AtlasPlacedLabel] = []
        for c in ordered {
            let a = alpha(c, viewWidth: viewWidth)
            guard a > 0.02 else { continue }
            let r = (x0: c.x - c.width / 2 - margin, y0: c.y - c.height / 2 - margin / 2,
                     x1: c.x + c.width / 2 + margin, y1: c.y + c.height / 2 + margin / 2)
            guard r.x1 > 0, r.x0 < viewWidth, r.y1 > 0, r.y0 < viewHeight else { continue }
            guard !taken.contains(where: { !(r.x1 <= $0.x0 || r.x0 >= $0.x1 || r.y1 <= $0.y0 || r.y0 >= $0.y1) }) else {
                continue
            }
            taken.append(r)
            out.append(AtlasPlacedLabel(id: c.id, x: c.x, y: c.y, alpha: a))
        }
        return out
    }
}

// MARK: - Globe → flat map

extension AtlasGlobeCamera {
    /// Degrees across the view at the globe's closest zoom: closer, its 4096 px texture would be soft, so a deeper
    /// pinch opens the flat map of the country under the centre instead (Andrea found the v2 detail level ugly).
    public static let closestDegrees = 24.0

    /// True when a pinch from `start` by `scale` asks for more than the globe's closest zoom (by a clear margin, so
    /// the hand-over is deliberate).
    public func asksForFlatMap(pinchFrom start: Double, scale: Double) -> Bool {
        let wanted = 1 + (start - 1) / max(scale, 0.05)
        return wanted < Self.minDistance - (Self.minDistance - 1) * 0.12
    }
}
