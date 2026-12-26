import Foundation

/// The globe's camera, as the app draws it: a unit sphere at the origin turned so that (`lon`, `lat`) faces a camera on
/// +Z at `distance` from the centre, north always up. The sphere's texture is the equirectangular `AtlasProjection`
/// (u = (lon + 180) / 360, v = (90 - lat) / 180), its point at (lon, lat) is (cos lat · sin lon, sin lat,
/// cos lat · cos lon) before the turn, and the turn is Rx(lat) · Ry(-lon): yaw around the poles is free, the pitch is
/// clamped (`maxPitch`), so the globe can never roll or go upside down.
///
/// Pure maths, shared by the app's gestures (taps, the finger following the surface), the scratch overlay (a place's
/// outline on screen) and the tests.
public struct AtlasGlobeCamera: Sendable, Equatable {
    /// The point facing the viewer.
    public var lon: Double
    public var lat: Double
    /// Camera distance from the centre, in globe radii (> 1).
    public var distance: Double
    /// Vertical field of view, degrees.
    public var fieldOfView: Double
    /// Viewport in points.
    public var width: Double
    public var height: Double

    /// The pitch stays within ±60° (Andrea: "impossible to keep it upright").
    public static let maxPitch = 60.0
    /// Pinch limits: about `closestDegrees` (24°) across the view at the 34° field of view, where the 4096 px texture is
    /// still sharp enough (a deeper pinch opens the flat map); at least this far out (the real limit is `farthest`, the
    /// whole globe with sky around it, which depends on the view's shape).
    public static let minDistance = 1.685
    public static let maxDistance = 4.6
    /// Closer only for the scratch reveal of a small place.
    public static let revealMinDistance = 1.015
    /// Home: Italy. `homeDistance` is only the start before the view's size is known: the home view is
    /// `wholeGlobeDistance`, the whole globe across most of the narrower side.
    public static let home = AtlasPoint(lon: 12.5, lat: 42.0)
    public static let homeDistance = 2.9

    public init(lon: Double = AtlasGlobeCamera.home.lon, lat: Double = AtlasGlobeCamera.home.lat,
                distance: Double = AtlasGlobeCamera.homeDistance, fieldOfView: Double = 34, width: Double = 390,
                height: Double = 700) {
        self.lon = AtlasGlobeCamera.wrap(lon)
        self.lat = AtlasGlobeCamera.clampPitch(lat)
        self.distance = distance
        self.fieldOfView = fieldOfView
        self.width = width
        self.height = height
    }

    public var center: AtlasPoint { AtlasPoint(lon: lon, lat: lat) }

    public static func clampPitch(_ lat: Double) -> Double { max(-maxPitch, min(maxPitch, lat)) }

    public static func clampDistance(_ d: Double, min lo: Double = AtlasGlobeCamera.minDistance) -> Double {
        max(lo, min(maxDistance, d))
    }

    /// Longitude in -180..<180.
    public static func wrap(_ lon: Double) -> Double {
        var l = lon.truncatingRemainder(dividingBy: 360)
        if l >= 180 { l -= 360 } else if l < -180 { l += 360 }
        return l
    }

    /// Focal length in points.
    public var focal: Double { (height / 2) / tan(fieldOfView * .pi / 360) }

    /// The distance at which the globe's disc spans `fill` of the view's narrower side (the silhouette of a sphere
    /// seen from `d` has radius focal / sqrt(d² - 1) on screen).
    public func wholeGlobeDistance(fill: Double = 0.84) -> Double {
        let radius = min(width, height) * fill / 2
        guard radius > 1 else { return Self.homeDistance }
        let k = focal / radius
        return (1 + k * k).squareRoot()
    }

    /// The farthest a pinch goes: the globe a bit smaller than at home, never closer than `maxDistance`.
    public var farthest: Double { max(Self.maxDistance, wholeGlobeDistance(fill: 0.6)) }

    /// `d` within this view's limits.
    public func clampedDistance(_ d: Double, min lo: Double = AtlasGlobeCamera.minDistance) -> Double {
        max(lo, min(farthest, d))
    }

    // MARK: sphere ↔ world

    /// The point of the sphere before the turn.
    public static func local(_ p: AtlasPoint) -> SIMD3<Double> {
        let la = p.lat * .pi / 180, lo = p.lon * .pi / 180
        return SIMD3(cos(la) * sin(lo), sin(la), cos(la) * cos(lo))
    }

    /// The point back from the sphere before the turn.
    public static func point(local v: SIMD3<Double>) -> AtlasPoint {
        let n = (v * v).sum().squareRoot()
        guard n > 0 else { return AtlasPoint(lon: 0, lat: 0) }
        let u = v / n
        return AtlasPoint(lon: atan2(u.x, u.z) * 180 / .pi, lat: asin(max(-1, min(1, u.y))) * 180 / .pi)
    }

    /// Sphere → world: Rx(lat) · Ry(-lon).
    public func world(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let a = -lon * .pi / 180, b = lat * .pi / 180
        let y1 = SIMD3(v.x * cos(a) + v.z * sin(a), v.y, -v.x * sin(a) + v.z * cos(a))
        return SIMD3(y1.x, y1.y * cos(b) - y1.z * sin(b), y1.y * sin(b) + y1.z * cos(b))
    }

    /// World → sphere: Ry(lon) · Rx(-lat).
    public func unturn(_ w: SIMD3<Double>) -> SIMD3<Double> {
        let b = -lat * .pi / 180, a = lon * .pi / 180
        let x1 = SIMD3(w.x, w.y * cos(b) - w.z * sin(b), w.y * sin(b) + w.z * cos(b))
        return SIMD3(x1.x * cos(a) + x1.z * sin(a), x1.y, -x1.x * sin(a) + x1.z * cos(a))
    }

    // MARK: screen

    public struct ScreenPoint: Sendable, Equatable {
        public var x: Double
        public var y: Double
        /// On the side facing the camera.
        public var visible: Bool
    }

    /// Where a point of the globe is on screen (points, y down).
    public func screen(_ p: AtlasPoint) -> ScreenPoint {
        let w = world(Self.local(p))
        let depth = distance - w.z
        let f = focal
        return ScreenPoint(x: width / 2 + f * w.x / depth, y: height / 2 - f * w.y / depth, visible: w.z * distance > 1)
    }

    /// The point of the globe under a screen point, nil off the globe.
    public func point(atScreen x: Double, _ y: Double) -> AtlasPoint? {
        let f = focal
        var d = SIMD3((x - width / 2) / f, -(y - height / 2) / f, -1.0)
        d /= (d * d).sum().squareRoot()
        let o = SIMD3(0.0, 0.0, distance)
        // |o + t d|² = 1
        let b = 2 * (o * d).sum(), c = (o * o).sum() - 1
        let disc = b * b - 4 * c
        guard disc >= 0 else { return nil }
        let t = (-b - disc.squareRoot()) / 2
        guard t > 0 else { return nil }
        return Self.point(local: unturn(o + t * d))
    }

    /// Radius of the globe's disc on screen, points.
    public var discRadius: Double {
        // the silhouette: the tangent cone from the camera, half-angle asin(1/d)
        let a = asin(1 / distance)
        return focal * tan(a)
    }

    // MARK: gestures

    /// Degrees of turn per point of finger travel at the centre of the view: the surface follows the finger.
    public var degreesPerPoint: Double { (distance - 1) / focal * 180 / .pi }

    /// The camera after the finger moved by (dx, dy) points: dragging right brings the west into view, dragging down
    /// the north. North stays up; the pitch stops at ±`maxPitch`.
    public func dragged(dx: Double, dy: Double) -> AtlasGlobeCamera {
        let k = degreesPerPoint
        var c = self
        // along a parallel the surface moves cos(lat) slower: keep it under the finger (bounded near the poles)
        c.lon = Self.wrap(lon - dx * k / max(cos(lat * .pi / 180), 0.5))
        c.lat = Self.clampPitch(lat + dy * k)
        return c
    }

    /// The camera after a pinch of `scale` from `start` (2 = fingers twice as far apart: twice as close to the surface).
    public func pinched(from start: Double, scale: Double) -> AtlasGlobeCamera {
        var c = self
        c.distance = clampedDistance(1 + (start - 1) / max(scale, 0.05))
        return c
    }

    /// Camera distance that shows `degrees` of the globe's surface across the view's height (for a place to fill it).
    public func distance(showing degrees: Double) -> Double {
        let rad = degrees * .pi / 180
        return 1 + rad / (2 * tan(fieldOfView * .pi / 360))
    }

    /// The camera on `box` (a place to reveal or a country tapped): its centre facing the viewer, zoomed so it fills
    /// about `fill` of the shorter side of the view.
    public func framing(_ box: AtlasBox, fill: Double = 0.7, minDistance: Double = AtlasGlobeCamera.minDistance)
        -> AtlasGlobeCamera {
        var c = self
        let mid = AtlasPoint(lon: (box.west + box.east) / 2, lat: (box.south + box.north) / 2)
        c.lon = Self.wrap(mid.lon)
        c.lat = Self.clampPitch(mid.lat)
        let midLat = mid.lat * .pi / 180
        let w = box.width * max(cos(midLat), 0.2), h = box.height
        let aspect = height / max(width, 1)
        let degrees = max(h, w * aspect) / max(fill, 0.1)
        c.distance = clampedDistance(distance(showing: degrees), min: minDistance)
        return c
    }

    /// A step between two cameras (0...1), along the shorter way round in longitude.
    public static func interpolate(_ a: AtlasGlobeCamera, _ b: AtlasGlobeCamera, _ t: Double) -> AtlasGlobeCamera {
        var c = b
        var dl = b.lon - a.lon
        if dl > 180 { dl -= 360 } else if dl < -180 { dl += 360 }
        c.lon = wrap(a.lon + dl * t)
        c.lat = a.lat + (b.lat - a.lat) * t
        // zoom out a little on long flights, like a plane
        let arc = min(1, (dl * dl + (b.lat - a.lat) * (b.lat - a.lat)).squareRoot() / 90)
        let lift = sin(t * .pi) * arc * 0.25 * max(a.distance, b.distance)
        c.distance = a.distance + (b.distance - a.distance) * t + lift
        return c
    }
}

/// Grid of the countries by 10° cell: a tap's country is found among a handful of outlines, not all ~250.
public struct AtlasCountryIndex: Sendable {
    private let outlines: [AtlasOutline]
    private var cells: [[Int]]
    static let cell = 10.0
    static let columns = 36
    static let rows = 18

    public init(_ world: [AtlasOutline]) {
        outlines = world
        cells = Array(repeating: [], count: Self.columns * Self.rows)
        for (i, o) in world.enumerated() {
            let b = o.box
            let r0 = Self.row(b.north), r1 = Self.row(b.south)
            // a box past 180° E wraps round
            let c0 = Int(((b.west + 180) / Self.cell).rounded(.down)), c1 = Int(((b.east + 180) / Self.cell).rounded(.down))
            guard c1 >= c0 else { continue }
            for r in r0...r1 {
                for c in c0...min(c1, c0 + Self.columns - 1) {
                    cells[r * Self.columns + ((c % Self.columns) + Self.columns) % Self.columns].append(i)
                }
            }
        }
    }

    private static func row(_ lat: Double) -> Int { max(0, min(rows - 1, Int(((90 - lat) / cell).rounded(.down)))) }

    private static func column(_ lon: Double) -> Int {
        let l = AtlasGlobeCamera.wrap(lon)
        return max(0, min(columns - 1, Int(((l + 180) / cell).rounded(.down))))
    }

    /// The country containing `p` (even-odd over its rings), nil at sea or in a hole (San Marino's own outline wins).
    public func country(at p: AtlasPoint) -> AtlasOutline? {
        let q = AtlasPoint(lon: AtlasGlobeCamera.wrap(p.lon), lat: p.lat)
        let candidates = cells[Self.row(q.lat) * Self.columns + Self.column(q.lon)]
        // smallest box first: an enclave is found before the country around it
        let sorted = candidates.sorted { outlines[$0].box.width * outlines[$0].box.height < outlines[$1].box.width * outlines[$1].box.height }
        for i in sorted where outlines[i].contains(q) { return outlines[i] }
        return nil
    }
}

extension AtlasOutline {
    /// Box of the largest ring (by box area): the mainland, so a country with far islands or territories is framed on
    /// its main landmass.
    public var mainBox: AtlasBox {
        var best = box
        var bestArea = -1.0
        for ring in rings where ring.count >= 3 {
            let lons = ring.map(\.lon), lats = ring.map(\.lat)
            guard let w = lons.min(), let e = lons.max(), let s = lats.min(), let n = lats.max() else { continue }
            let area = (e - w) * (n - s) * max(cos((s + n) / 2 * .pi / 180), 0.1)
            if area > bestArea {
                bestArea = area
                best = AtlasBox(west: w, south: s, east: e, north: n)
            }
        }
        return best
    }

    /// The rings worth showing next to the mainland: those within `degrees` of the main box (an island off the coast,
    /// not a territory on the other side of the world).
    public func rings(near box: AtlasBox, degrees: Double) -> [[AtlasPoint]] {
        let grown = AtlasBox(west: box.west - degrees, south: box.south - degrees, east: box.east + degrees,
                             north: box.north + degrees)
        return rings.filter { ring in ring.contains { grown.contains($0) } }
    }

    /// Where a label goes: inside the mainland, in the middle of the widest stretch of land along a parallel near
    /// its middle (a box centre can fall in the sea or in a neighbour).
    public var labelPoint: AtlasPoint {
        let b = mainBox
        var best: AtlasPoint?
        var bestWidth = -1.0
        for f in [0.5, 0.4, 0.6, 0.3, 0.7] {
            let lat = b.south + (b.north - b.south) * f
            var xs: [Double] = []
            for ring in rings where ring.count >= 3 {
                var j = ring.count - 1
                for i in 0..<ring.count {
                    let a = ring[i], c = ring[j]
                    if (a.lat > lat) != (c.lat > lat) {
                        xs.append(a.lon + (lat - a.lat) / (c.lat - a.lat) * (c.lon - a.lon))
                    }
                    j = i
                }
            }
            xs.sort()
            var k = 0
            while k + 1 < xs.count {
                let w = xs[k + 1] - xs[k], mid = (xs[k] + xs[k + 1]) / 2
                if w > bestWidth, mid >= b.west, mid <= b.east {
                    bestWidth = w
                    best = AtlasPoint(lon: mid, lat: lat)
                }
                k += 2
            }
            if bestWidth > (b.east - b.west) * 0.3 { break }
        }
        return best ?? center
    }

    /// A rough centre (the main box's).
    public var center: AtlasPoint {
        let b = mainBox
        return AtlasPoint(lon: (b.west + b.east) / 2, lat: (b.south + b.north) / 2)
    }
}

extension AtlasProjection {
    /// Texture coordinates (0...1) of a point: the inverse of `point(u:v:)`.
    public static func uv(_ p: AtlasPoint) -> (u: Double, v: Double) {
        ((AtlasGlobeCamera.wrap(p.lon) + 180) / 360, (90 - p.lat) / 180)
    }
}

/// The flat country map (sheet and full screen, drawn from the shapes, no map tiles): equirectangular with the
/// longitudes shrunk by cos of the country's middle latitude, so shapes keep their proportions; fitted into a view and
/// then zoomed (`scale`) and moved (`offset`) by the fingers.
public struct AtlasFlatProjection: Sendable, Equatable {
    /// What is fitted into the view at scale 1.
    public var box: AtlasBox
    public var width: Double
    public var height: Double
    /// Zoom on top of the fit (1 = the whole box), and the move in view points.
    public var scale: Double = 1
    public var offsetX: Double = 0
    public var offsetY: Double = 0
    public var padding: Double

    public init(box: AtlasBox, width: Double, height: Double, padding: Double = 12) {
        self.box = box
        self.width = width
        self.height = height
        self.padding = padding
    }

    /// cos of the middle latitude.
    public var squeeze: Double { max(0.15, cos((box.south + box.north) / 2 * .pi / 180)) }

    /// View points per degree of latitude at scale 1.
    public var fitScale: Double {
        let w = max(box.width * squeeze, 1e-6), h = max(box.height, 1e-6)
        return min((width - 2 * padding) / w, (height - 2 * padding) / h)
    }

    public func view(_ p: AtlasPoint) -> (x: Double, y: Double) {
        let k = fitScale * scale
        let cx = (box.west + box.east) / 2, cy = (box.south + box.north) / 2
        var lon = p.lon
        // a country across the antimeridian keeps its pieces together
        if lon - cx > 180 { lon -= 360 } else if lon - cx < -180 { lon += 360 }
        return (width / 2 + offsetX + (lon - cx) * squeeze * k, height / 2 + offsetY - (p.lat - cy) * k)
    }

    public func point(_ x: Double, _ y: Double) -> AtlasPoint {
        let k = fitScale * scale
        let cx = (box.west + box.east) / 2, cy = (box.south + box.north) / 2
        return AtlasPoint(lon: AtlasGlobeCamera.wrap(cx + (x - width / 2 - offsetX) / (squeeze * k)),
                          lat: cy - (y - height / 2 - offsetY) / k)
    }

    /// Zoom by `factor` keeping the point under (x, y) still, within 1...`maxScale` (by default ~6 m per point).
    public func zoomed(by factor: Double, at x: Double, _ y: Double, maxScale: Double? = nil) -> AtlasFlatProjection {
        var p = self
        let s = max(1, min(maxScale ?? self.maxScale, scale * factor))
        let f = s / scale
        p.offsetX = (offsetX - (x - width / 2)) * f + (x - width / 2)
        p.offsetY = (offsetY - (y - height / 2)) * f + (y - height / 2)
        p.scale = s
        return p.clamped()
    }

    /// Keeps some of the box on screen.
    public func clamped() -> AtlasFlatProjection {
        var p = self
        let k = fitScale * scale
        let halfW = box.width * squeeze * k / 2 + width / 3, halfH = box.height * k / 2 + height / 3
        let limX = max(0, halfW - width / 2 + width / 3), limY = max(0, halfH - height / 2 + height / 3)
        p.offsetX = max(-limX, min(limX, offsetX))
        p.offsetY = max(-limY, min(limY, offsetY))
        return p
    }
}

// MARK: - Detail level

extension AtlasGlobeCamera {
    /// Degrees of surface across the view's height at the centre.
    public var visibleDegrees: Double { 2 * (distance - 1) * tan(fieldOfView * .pi / 360) * 180 / .pi }

    /// Past this zoom the 4096 px world texture is blurry: a sharp detail texture of the visible area is drawn.
    public static let detailBelowDegrees = 40.0

    public var wantsDetail: Bool { visibleDegrees < Self.detailBelowDegrees }

    /// The part of the globe on screen (sampled on a grid), grown by `margin` of its size so small moves stay sharp;
    /// nil when it crosses the antimeridian or nears a pole (the world texture stays).
    public func visibleBox(margin: Double = 0.35) -> AtlasBox? {
        var lons: [Double] = [], lats: [Double] = []
        let n = 8
        for i in 0...n {
            for j in 0...n {
                let x = width * Double(i) / Double(n), y = height * Double(j) / Double(n)
                guard let p = point(atScreen: x, y) else { continue }
                var lon = p.lon
                if lon - self.lon > 180 { lon -= 360 } else if lon - self.lon < -180 { lon += 360 }
                lons.append(lon)
                lats.append(p.lat)
            }
        }
        guard let w = lons.min(), let e = lons.max(), let s = lats.min(), let nn = lats.max() else { return nil }
        let dw = (e - w) * margin, dh = (nn - s) * margin
        let box = AtlasBox(west: w - dw, south: max(-85, s - dh), east: e + dw, north: min(85, nn + dh))
        guard box.west >= -180, box.east <= 180, box.width < 120 else { return nil }
        return box
    }

    /// Pixels of a detail texture of `box` so it is as sharp as the screen (`pixelsPerPoint` = the screen's scale),
    /// within `maxSide`.
    public func detailSize(_ box: AtlasBox, pixelsPerPoint: Double, maxSide: Int = 2048) -> (width: Int, height: Int) {
        // points per degree of latitude at the centre
        let ppd = height / max(visibleDegrees, 1e-6)
        let k = min(Double(maxSide) / max(box.width, box.height), ppd * pixelsPerPoint)
        return (max(64, min(maxSide, Int(box.width * k))), max(64, min(maxSide, Int(box.height * k))))
    }
}
