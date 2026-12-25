import Foundation

/// How much of a place's grey coating was scratched off: a grid over the polygon's box, each cell inside the polygon
/// (even-odd, holes and islands included) counted once when the coin passes over it. Works in any flat coordinates
/// (map points, texture pixels): only the polygon and the strokes must share them.
public struct AtlasScratchMask: Sendable, Equatable {
    public typealias Point = AtlasProjection.Pixel

    /// Share of the place to scratch before the rest clears by itself.
    public static let revealThreshold = 0.6

    public let minX: Double
    public let minY: Double
    /// Side of one cell.
    public let cell: Double
    public let columns: Int
    public let rows: Int
    private var inside: [Bool]
    private var scratched: [Bool]
    public private(set) var insideCount: Int
    public private(set) var scratchedInside: Int

    /// `resolution`: cells along the longer side of the box.
    public init(rings: [[Point]], resolution: Int = 96) {
        let pts = rings.flatMap { $0 }
        let x0 = pts.map(\.x).min() ?? 0, x1 = pts.map(\.x).max() ?? 0
        let y0 = pts.map(\.y).min() ?? 0, y1 = pts.map(\.y).max() ?? 0
        let side = max(x1 - x0, y1 - y0, 1e-9)
        let res = max(4, resolution)
        cell = side / Double(res)
        minX = x0
        minY = y0
        columns = max(1, Int(((x1 - x0) / cell).rounded(.up)))
        rows = max(1, Int(((y1 - y0) / cell).rounded(.up)))
        var inside = [Bool](repeating: false, count: columns * rows)
        var count = 0
        for r in 0..<rows {
            let y = y0 + (Double(r) + 0.5) * cell
            for c in 0..<columns {
                let p = Point(x: x0 + (Double(c) + 0.5) * cell, y: y)
                if Self.contains(rings, p) {
                    inside[r * columns + c] = true
                    count += 1
                }
            }
        }
        self.inside = inside
        scratched = [Bool](repeating: false, count: columns * rows)
        insideCount = count
        scratchedInside = 0
    }

    /// Share of the place scratched off, 0...1 (a place too small for one cell counts as scratched at the first touch).
    public var coverage: Double {
        guard insideCount > 0 else { return scratchedAny ? 1 : 0 }
        return Double(scratchedInside) / Double(insideCount)
    }

    public var isRevealed: Bool { coverage >= Self.revealThreshold }

    private var scratchedAny = false

    /// Whether a point is inside the place (its cell's centre is).
    public func isInside(_ p: Point) -> Bool {
        guard let i = index(p) else { return false }
        return inside[i]
    }

    /// The coin at `p` with radius `radius`.
    public mutating func scratch(at p: Point, radius: Double) {
        let r = max(radius, cell / 2)
        let c0 = Int(((p.x - r - minX) / cell).rounded(.down)), c1 = Int(((p.x + r - minX) / cell).rounded(.down))
        let r0 = Int(((p.y - r - minY) / cell).rounded(.down)), r1 = Int(((p.y + r - minY) / cell).rounded(.down))
        guard c1 >= 0, r1 >= 0, c0 < columns, r0 < rows else { return }
        let rr = r * r
        for row in max(0, r0)...min(rows - 1, r1) {
            let cy = minY + (Double(row) + 0.5) * cell
            for col in max(0, c0)...min(columns - 1, c1) {
                let cx = minX + (Double(col) + 0.5) * cell
                let dx = cx - p.x, dy = cy - p.y
                guard dx * dx + dy * dy <= rr else { continue }
                let i = row * columns + col
                if !scratched[i] {
                    scratched[i] = true
                    if inside[i] { scratchedInside += 1 }
                }
            }
        }
        if insideCount == 0, Self.distanceToBox(p, minX: minX, minY: minY, columns: columns, rows: rows, cell: cell) <= r {
            scratchedAny = true
        }
    }

    /// The coin dragged from `a` to `b`.
    public mutating func scratch(from a: Point, to b: Point, radius: Double) {
        let len = hypot(b.x - a.x, b.y - a.y)
        let step = max(cell / 2, radius / 3)
        let n = max(1, Int((len / step).rounded(.up)))
        for i in 0...n {
            let t = Double(i) / Double(n)
            scratch(at: Point(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), radius: radius)
        }
    }

    /// A whole stroke.
    public mutating func scratch(path: [Point], radius: Double) {
        guard let first = path.first else { return }
        scratch(at: first, radius: radius)
        for (a, b) in zip(path, path.dropFirst()) { scratch(from: a, to: b, radius: radius) }
    }

    private func index(_ p: Point) -> Int? {
        let c = Int(((p.x - minX) / cell).rounded(.down)), r = Int(((p.y - minY) / cell).rounded(.down))
        guard c >= 0, r >= 0, c < columns, r < rows else { return nil }
        return r * columns + c
    }

    private static func distanceToBox(_ p: Point, minX: Double, minY: Double, columns: Int, rows: Int, cell: Double) -> Double {
        let maxX = minX + Double(columns) * cell, maxY = minY + Double(rows) * cell
        let dx = max(minX - p.x, 0, p.x - maxX), dy = max(minY - p.y, 0, p.y - maxY)
        return hypot(dx, dy)
    }

    /// Even-odd point in polygon in flat coordinates.
    public static func contains(_ rings: [[Point]], _ p: Point) -> Bool {
        var inside = false
        for ring in rings where ring.count >= 3 {
            var j = ring.count - 1
            for i in 0..<ring.count {
                let a = ring[i], b = ring[j]
                if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                    inside.toggle()
                }
                j = i
            }
        }
        return inside
    }
}

/// The automatic scratch: a coin's zig-zag over a place's box, slightly slanted and wobbly like a hand, the same for
/// a given seed. Drawn clipped to the place, so the strokes may overshoot the outline.
public enum AtlasStrokes {
    public typealias Point = AtlasProjection.Pixel

    /// Points of one continuous stroke covering the box with a coin of diameter `brush`.
    public static func zigzag(minX: Double, minY: Double, maxX: Double, maxY: Double, brush: Double, seed: UInt64 = 1)
        -> [Point] {
        let w = max(maxX - minX, 1e-9), h = max(maxY - minY, 1e-9)
        let b = max(brush, min(w, h) / 200)
        var rng = SplitMix64(seed: seed)
        let spacing = b * 0.62 // overlapping passes: no stripes left between them
        let slant = spacing * 0.9 // each pass drifts down while it crosses: a hand's diagonal
        let margin = b * 0.4
        var out: [Point] = []
        var y = minY - margin - slant // passes are parallel (slanted the same way both ways): even spacing
        var leftToRight = true
        let segments = max(2, Int((w / (b * 0.8)).rounded(.up)))
        while y <= maxY + margin {
            let phase = rng.unit() * .pi * 2
            for s in 0...segments {
                let t = Double(s) / Double(segments)
                let xn = leftToRight ? t : 1 - t
                let x = minX - margin + (w + 2 * margin) * xn
                let wobble = sin(t * .pi * 3 + phase) * spacing * 0.18 + (rng.unit() - 0.5) * spacing * 0.12
                out.append(Point(x: x, y: y + slant * xn + wobble))
            }
            y += spacing
            leftToRight.toggle()
        }
        return out
    }

    /// Total length of a stroke (for pacing the animation at a steady coin speed).
    public static func length(_ path: [Point]) -> Double {
        zip(path, path.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The point at `fraction` (0...1) of the stroke's length, and the index of the segment it is on.
    public static func point(along path: [Point], fraction: Double) -> (point: Point, segment: Int)? {
        guard let first = path.first else { return nil }
        guard path.count > 1 else { return (first, 0) }
        let total = length(path)
        var left = min(1, max(0, fraction)) * total
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i]
            let d = hypot(b.x - a.x, b.y - a.y)
            if left <= d, d > 0 {
                let t = left / d
                return (Point(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), i - 1)
            }
            left -= d
        }
        return (path[path.count - 1], path.count - 2)
    }
}

/// Small deterministic generator (same strokes for the same place on every launch).
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// 0..<1.
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

extension AtlasStrokes {
    /// A stable seed for a place id (FNV-1a).
    public static func seed(_ id: String) -> UInt64 {
        var v: UInt64 = 0xcbf29ce484222325
        for b in id.utf8 {
            v ^= UInt64(b)
            v = v &* 0x100000001b3
        }
        return v
    }
}
